#!/usr/bin/env bash
set -euo pipefail

cmdline=/boot/firmware/cmdline.txt
firmware=/boot/firmware/config.txt
keyboard=/etc/default/keyboard
keymap=/usr/share/keymaps/tca8418_keypad_m5stack_keymap.map
backup=/var/backups/cardputer-zero-console
lock=/run/cardputer-zero-console.lock
launcher=APPLaunch.service
splash=fb_load.service
getty=getty@tty1.service

usage() {
    cat <<'EOF'
Usage: cardputer-console.sh [status|apply|restore]

  status   Show the LCD and boot configuration (default).
  apply    Set up a native Linux login on the LCD for the next boot.
  restore  Restore the saved settings for the next boot.

Run on the Cardputer Zero as the account that normally runs APPLaunch.
The script uses sudo for system settings. Reboot separately when ready.
EOF
}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

show_status() {
    local launcher_state
    launcher_state=$(systemctl --user show -p UnitFileState --value "$launcher")
    printf 'Internal LCD: %s\n' "$framebuffer"
    printf 'Active virtual terminal: %s\n' "$(cat /sys/class/tty/tty0/active)"
    printf 'Default boot target: %s\n' "$(systemctl get-default)"
    printf 'APPLaunch user unit: %s\n' "$launcher_state"
    printf 'LCD splash unit: %s\n' "$(systemctl show -p UnitFileState --value "$splash")"
    printf 'tty1 login unit: %s\n' "$(systemctl show -p UnitFileState --value "$getty")"
    printf 'Framebuffer console settings (running / next boot):\n'
    awk '
        {
            printf "  %s", FILENAME
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^fbcon=map:|^console=tty[0-9]+$/) printf " %s", $i
            }
            print ""
        }
    ' /proc/cmdline "$cmdline"
    sed -nE '/^[[:blank:]]*(export[[:blank:]]+)?KMAP[[:blank:]]*=/p' "$keyboard"
}

read_backup() {
    local saved
    saved=$(sudo cat "$backup/state") ||
        die "No complete backup at $backup."
    mapfile -t previous <<< "$saved"
    [[ ${#previous[@]} == 5 && ${previous[0]} == "$(id -u)" ]] ||
        die 'Run this as the account that created the backup.'
}

write_file() {
    local path=$1 temporary
    temporary=$(sudo mktemp -- "${path}.cardputer-console.XXXXXX")
    if ! sudo cp -p -- "$path" "$temporary" ||
        ! sudo tee "$temporary" >/dev/null ||
        ! sudo mv -fT -- "$temporary" "$path"; then
        sudo rm -f -- "$temporary"
        die "Could not update $path. The backup is at $backup."
    fi
}

apply_console() {
    local boot_line target launcher_state splash_state getty_state staging
    local -a boot_lines

    mapfile -t boot_lines < "$cmdline"
    [[ ${#boot_lines[@]} == 1 && -n ${boot_lines[0]} ]] ||
        die "Expected a single nonempty line in $cmdline."
    if grep -Eq '^[[:blank:]]*cmdline[[:blank:]]*=' "$firmware"; then
        die "Found a custom cmdline path in $firmware."
    fi
    boot_line=$(awk -v fb="${framebuffer#/dev/fb}" '{
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^console=tty[0-9]+$/) {
                if (!tty++) printf "console=tty1 "
            } else if ($i !~ /^fbcon=map:/ && $i != "splash") {
                printf "%s ", $i
            }
        }
        if (!tty) printf "console=tty1 "
        printf "fbcon=map:%s\n", fb
    }' "$cmdline")

    if ! sudo test -e "$backup"; then
        target=$(systemctl get-default)
        launcher_state=$(systemctl --user show -p UnitFileState --value "$launcher")
        splash_state=$(systemctl show -p UnitFileState --value "$splash")
        getty_state=$(systemctl show -p UnitFileState --value "$getty")
        case $launcher_state in
            enabled|disabled|masked) ;;
            *) die "Unexpected APPLaunch unit state: ${launcher_state:-missing}." ;;
        esac
        case $splash_state in
            enabled|disabled|masked|'') ;;
            *) die "Unexpected LCD splash unit state: $splash_state." ;;
        esac
        case $getty_state in
            enabled|disabled) ;;
            *) die "Unexpected tty1 login unit state: ${getty_state:-missing}." ;;
        esac
        staging=$(sudo mktemp -d -- "$backup.pending.XXXXXX")
        if ! sudo cp -p -- "$cmdline" "$firmware" "$keyboard" "$staging/" ||
            ! printf '%s\n' "$(id -u)" "$target" "$launcher_state" "${splash_state:-missing}" "$getty_state" |
                sudo tee "$staging/state" >/dev/null ||
            ! sudo mv -T -- "$staging" "$backup"; then
            sudo rm -r -- "$staging"
            die "Could not save the original settings at $backup."
        fi
    fi
    read_backup
    printf 'Backup saved at %s\n' "$backup"

    printf '%s\n' "$boot_line" | write_file "$cmdline"
    sed -E '/^[[:blank:]]*splash_screen[[:blank:]]*=/s/^/#/' "$firmware" | write_file "$firmware"
    awk -v keymap="$keymap" '
        !/^[[:blank:]]*(export[[:blank:]]+)?KMAP[[:blank:]]*=/ { print }
        END { printf "KMAP=\"%s\"\n", keymap }
    ' "$keyboard" | write_file "$keyboard"
    sudo -H setupcon --keyboard-only --save-only
    sudo systemctl set-default multi-user.target
    if [[ ${previous[4]} == disabled ]]; then sudo systemctl enable "$getty"; fi
    if [[ ${previous[3]} == enabled ]]; then sudo systemctl disable "$splash"; fi
    # A per-user mask also covers a launcher enabled globally by the OS image.
    if [[ ${previous[2]} == enabled ]]; then systemctl --user mask "$launcher"; fi
    printf 'Console setup is ready. Reboot with sudo reboot.\n'
}

restore_console() {
    local path
    read_backup
    for path in "$cmdline" "$firmware" "$keyboard"; do
        sudo cat -- "$backup/${path##*/}" | write_file "$path"
    done
    sudo -H setupcon --keyboard-only --save-only
    sudo systemctl set-default "${previous[1]}"
    if [[ ${previous[4]} == disabled ]]; then sudo systemctl disable "$getty"; fi
    if [[ ${previous[3]} == enabled ]]; then sudo systemctl enable "$splash"; fi
    if [[ ${previous[2]} == enabled ]]; then systemctl --user unmask "$launcher"; fi
    sudo mv -T -- "$backup" "$backup.restored-$(date +%Y%m%d-%H%M%S)-$$"
    printf 'Previous settings restored. Reboot with sudo reboot.\n'
}

action=${1:-status}
case $action in
    -h|--help) usage; exit 0 ;;
    status|apply|restore) [[ $# -le 1 ]] || die 'Pass at most one command.' ;;
    *) usage >&2; exit 2 ;;
esac

[[ $(uname -s) == Linux ]] || die 'Run this on the Cardputer Zero.'
framebuffer=$(readlink -e /dev/fb_lcd || true)

if [[ $action == status ]]; then
    framebuffer=${framebuffer:-missing /dev/fb_lcd}
    show_status
else
    (( EUID != 0 )) || die 'Run this as the APPLaunch user without sudo.'
    for path in "$cmdline" "$firmware" "$keyboard"; do
        [[ -f $path && ! -L $path ]] || die "Expected a regular file at $path."
    done
    systemctl --user show -p LoadState --value "$launcher" >/dev/null
    sudo -v
    sudo touch -- "$lock"
    sudo chmod 0644 -- "$lock"
    exec 9<"$lock"
    flock -n 9 || die 'Another console setup command is running.'
    if [[ $action == apply ]]; then
        [[ $framebuffer =~ ^/dev/fb[0-9]$ && -c $framebuffer ]] ||
            die 'Expected /dev/fb_lcd to point to the internal framebuffer.'
        [[ -r $keymap ]] || die "Could not read the factory keyboard map at $keymap."
        apply_console
    else
        restore_console
    fi
fi
