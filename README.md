<p align="center"><img src="assets/icon.png" width="128" alt="Mac-Akko"></p>

# mac-akko

**Mac-Akko** is a macOS menu bar app for checking Akko keyboard battery and adjusting lighting.

- Battery percentage at a glance.
- Lighting on/off, brightness and effects, with animated previews.
- Works in light and dark mode. Data stays on your Mac.

<img src="assets/preview.png" width="344" alt="Mac-Akko panel with demo battery data">

## Requirements

- Apple Silicon Mac, macOS 14 or later.
- Akko Armor Alice (Year of the Snake edition, ID 2655, firmware 109): USB lighting on/off and brightness are tested.
- Alice battery is an estimate. It needs firmware with the ABT1 telemetry extension and a full-charge calibration on this Mac; the factory firmware doesn't support it. Firmware is not included.
- Akko MU02 with the QMK firmware below.

## Install

1. Download and unzip from Releases, then move `Mac-Akko.app` to Applications.
2. Open the app. For the Alice, allow Mac-Akko under System Settings → Privacy & Security → Input Monitoring, then reopen it.
3. Click the keyboard icon in the menu bar.

The app isn't notarized yet, so macOS may block it the first time it opens.

## Build

With Xcode Command Line Tools installed:

```sh
zsh scripts/build.sh
open build/Mac-Akko.app
```

Package: `zsh scripts/package.sh`.

## Akko MU02 (QMK firmware)

Mac-Akko also controls an Akko MU02 running the QMK port in [adityaxavier/qmk_firmware](https://github.com/adityaxavier/qmk_firmware/tree/master/keyboards/akko/mu02) (`via` keymap). It talks to the keyboard over the VIA raw HID interface, so it works over USB and the 2.4G dongle (not Bluetooth: the module offers no control channel there), and does not need Input Monitoring for the MU02. Over Bluetooth the menu bar still shows the MU02 battery level, read from macOS.

When an MU02 is connected the panel shows:

- battery level and charging state, also shown in the menu bar;
- the connection (USB, 2.4G);
- lighting on/off, brightness, speed, colour and effect;
- how long the keyboard waits before sleeping on battery;
- what the ISO key next to Z (§ ±) does.

All changes are saved on the keyboard.

## License

[MIT](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.txt)
