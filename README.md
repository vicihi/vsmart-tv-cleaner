# Vsmart TV cleaner

Turns off background bloat on a Vsmart (VinSmart) Android TV and replaces its home screen with a simple one: your apps, the HDMI ports and Settings.

It runs from a Linux PC over Wi-Fi. You don't need a cable or root, and Undo reverses the changes.

**100% vibe coded with Claude Opus 5.6.**

![Simple Home](docs/simple-home.png)

*Simple Home in a test render. On a TV, the plain blocks show each app's own picture.*

## Before you start

- This is an unofficial project, not connected to VinSmart or Google. Use it at your own risk.
- It was developed against a simulated TV. TVs differ, so test your remote, HDMI ports and sound after each step.
- Simple Home needs Android 6 or later. The limit on background apps needs Android 9 or later.
- TVs with the newer Google TV home screen keep it. The other options still work.

## Set up the TV

Vietnamese menu names are in brackets.

1. Open **Settings > Device Preferences > About** (Cài đặt > Tuỳ chọn thiết bị > Giới thiệu) and press OK on **Build** (Bản dựng) 7 times.
2. Go back and open **Developer options** (Tuỳ chọn nhà phát triển). Turn on **USB debugging** (Gỡ lỗi USB), and **Network debugging** (Gỡ lỗi qua mạng) if it is listed.
3. Note the TV's IP address in **Settings > Network & Internet**, under your Wi-Fi.

## Run it

On Linux Mint or Ubuntu, with the PC on the same router as the TV:

```bash
sudo apt install adb
bash vsmart-tv.sh
```

Type the IP address, or press Enter to search for the TV. When the TV asks, tick **Always allow from this computer** and choose OK.

Use the options in order, then run option 1 again to compare.

| Option | Command | What it does |
|---|---|---|
| 1 | `check` | Shows memory, storage and the heaviest apps, and saves a report. Changes nothing. |
| 2 | `debloat` | Turns off background bloat, and asks about optional items |
| 3 | `apps` | Lets you pick apps you never use and turn them off |
| 4 | `home` | Installs Simple Home, and lets you try it before it replaces the old home screen |
| 5 | `speed` | Shortens animations, stops installed apps running off screen, clears caches |
| 6 | `restart` | Restarts the TV and checks the home screen |
| 7 | `undo` | Turns everything back on and restores the old home screen |
| | `enable PACKAGE` | Turns one app back on |

You can also run one step directly, for example `bash vsmart-tv.sh check`.

When you finish, turn **USB debugging** off again, so nobody else on your network can control the TV.

## Undo

Choose option 7. The script records each change in `~/vsmart-tv-backup` before making it, so keep that folder. It contains your TV's serial number, so don't publish it.

Undo does not bring back cleared caches, which apps rebuild by themselves.

If the script can't run and the home screen is broken:

```bash
adb connect TV_IP:5555
adb shell pm enable com.google.android.tvlauncher
adb shell input keyevent KEYCODE_HOME
```

## Known limits

- **HDMI ports** are the least certain part, because TV makers handle them differently. The remote's Input button still works.
- **Heavy apps** still take time to load. This frees memory and stops background work, but it can't make the hardware faster.
- **Google Assistant and Chromecast** stay on unless you choose to turn them off.

## Change the default apps

Simple Home first shows VTVgo, MyTV, YouTube, Spotify, Crossy Road, Google Play Store and VLC. Other apps go to **Hidden apps**.

On the TV, hold OK on an app to move it, hide it, or open its info page to uninstall it.

To change the defaults, edit `WANTED` in `vsmart-tv.sh` and `rank()` in `simple-home/src/home/simple/tv/Apps.java`, then rebuild.

## Rebuild Simple Home

The app is stored inside `vsmart-tv.sh` as base64 text. It asks for no permissions. To build it yourself:

```bash
sudo apt install aapt apksigner zipalign dalvik-exchange libandroid-23-java default-jdk-headless
cd simple-home
bash build.sh
bash embed.sh
```

The first build creates your own `signing.keystore`. Keep it private and keep a copy, because Android only accepts updates signed with the same key. If a TV already has Simple Home signed with another key, run Undo first.

For an update, also raise `versionCode` in `AndroidManifest.xml`.

## Credits

These projects helped with research. No code was copied from them.

- [xyz-tvhome](https://github.com/yendangn/xyz-tvhome)
- [android-tv-debloat](https://github.com/QuietRoar/android-tv-debloat)
- [TV_DEBLOAT](https://github.com/tfthushaar/TV_DEBLOAT)

## License

[MIT](LICENSE)
