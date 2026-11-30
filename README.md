# Cardputer Zero LCD console

Boot the M5Stack Cardputer Zero into a native Linux text console on its built-in LCD. The built-in keyboard works with the factory keymap, and the screen shows either a login prompt or a shell depending on the existing `tty1` login settings.

This setup targets the M5Stack Raspberry Pi OS image. The reference device runs Debian 13 and exposes the internal LCD as `/dev/fb_lcd`, which resolves to `/dev/fb0` on that device. Start with SSH working and run the script as the account that normally runs APPLaunch. [M5Stack SSH setup](https://docs.m5stack.com/en/compute/cardputerzero/image)

## Set up the console

1. From the folder containing the script on your computer, copy it to the Cardputer and connect over SSH. Substitute your own username and hostname or IP address.

   ```bash
   scp cardputer-console.sh pi@cardputer.local:~/
   ssh pi@cardputer.local
   ```

2. On the Cardputer, inspect the current setup, then apply the changes.

   ```bash
   bash ~/cardputer-console.sh status
   bash ~/cardputer-console.sh apply
   ```

3. When ready, run `sudo reboot`. For the first boot, use the same display connections you had when you ran `apply`, so that the internal framebuffer keeps the same number. Look for `tty1` on the built-in screen. You can also reconnect over SSH and run `status` again to see both the running kernel settings and those saved for the next boot.

## What apply does

- Boots to `multi-user.target` and enables the `tty1` login service when needed.
- Maps the Linux framebuffer console to the device behind `/dev/fb_lcd`.
- Prevents APPLaunch from starting for your account. When APPLaunch was enabled, the script uses a per-user systemd mask, which also works if the image enabled APPLaunch globally.
- Disables the vendor LCD splash service when enabled and comments out the firmware's `splash_screen=` setting.
- Configures Debian's console setup to load the factory TCA8418 keyboard map, including the keys printed in blue.

The script makes its changes for the next boot. It keeps the existing `tty1` login policy, including any autologin already configured on the image. It saves the original boot files, keymap configuration, and relevant systemd settings in `/var/backups/cardputer-zero-console` before changing them. Repeated runs reuse that backup.

## Restore the previous setup

Over SSH, use the same account that ran `apply`. Restore also works if the LCD is blank or the framebuffer device is missing.

```bash
bash ~/cardputer-console.sh restore
sudo reboot
```

Restore replaces `cmdline.txt`, `config.txt`, and `/etc/default/keyboard` with the saved copies, so save any later edits to those files first. After a successful restore, the script archives the backup alongside the original path with a `.restored-` suffix.

The status command was checked on a physical Cardputer Zero already running the LCD console. Apply and restore were exercised against temporary copies with service commands simulated. A fresh-image reboot with this script remains untested.

## References

- [M5Stack APPLaunch source and user service](https://github.com/CardputerZero/launcher/#applaunch)
- [Linux framebuffer console and the map boot option](https://www.kernel.org/doc/html/latest/fb/fbcon.html)
- [Raspberry Pi boot configuration](https://www.raspberrypi.com/documentation/computers/configuration.html)
