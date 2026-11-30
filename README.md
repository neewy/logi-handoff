# Logi Handoff

A tiny macOS menu bar app that moves your Logitech keyboard **and** mouse to another computer at the same time.

Logitech Easy-Switch devices remember up to three computers ("slots"), but you have to press the switch button on every device. Logi Handoff sends one command to all of them: pick a computer from the menu bar or press a shortcut, and both the keyboard and the mouse move over.

## Features

- Menu bar keyboard and mouse symbols, each lit when that device is connected to this Mac and dimmed when it isn't.
- A colored dot for the computer your keyboard and mouse are on (slot 1 blue, 2 green, 3 orange). The same dots mark the slots in the menu.
- **Send to…** moves every connected Logitech device to that slot.
- Global shortcuts: **⌃⌥⌘1**, **⌃⌥⌘2**, **⌃⌥⌘3**.
- **Slots…**: choose which slots appear in the menu and give them names (e.g. *Work*, *Personal*). Without a name, the app uses the computer name the device stores, if it has one.
- A device that is asleep when you switch follows as soon as it wakes (within 15 s).
- Launch at login.

## Requirements

- macOS 13 or later, Apple silicon or Intel.
- Logitech devices with Easy-Switch, connected over **Bluetooth** (Logi Bolt and Unifying receivers are not supported yet).
- Xcode (or the Xcode command line tools) to build.

Tested with an MX Master 3 and an MX Mechanical Mini.

## Build and install

### With Xcode

1. `git clone https://github.com/neewy/logi-handoff.git`
2. Open `LogiHandoff.xcodeproj`.
3. Press **⌘R** to build and run. To keep it, choose **Product › Show Build Folder in Finder** and copy `LogiHandoff.app` to `/Applications`.

The project signs the app with "Sign to Run Locally", so no Apple developer account is needed.

### From the command line

```sh
./build.sh          # builds a universal app and installs it to ~/Applications
./build.sh test     # runs the unit tests
./build.sh dist     # also writes dist/LogiHandoff.zip to copy to another Mac
```

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). After changing `project.yml`, run `xcodegen generate`.

### Permissions

Logi Handoff needs **Input Monitoring** to talk to your keyboard and mouse. On first launch the menu shows **Open Privacy Settings…**: turn on Logi Handoff in System Settings › Privacy & Security › Input Monitoring, then choose **Relaunch After Allowing**.

macOS ties this permission to the app's signature. `./build.sh` signs with your **Apple Development** certificate when you have one (any free Apple ID added in Xcode gives you one), so the permission survives rebuilds. In Xcode, pick your team under *Signing & Capabilities* for the same effect. With an ad-hoc signature ("Sign to Run Locally"), macOS treats every rebuild as a new app: remove Logi Handoff from the Input Monitoring list, add it again and relaunch.

## Use it on every computer

Once your keyboard and mouse switch to another computer, they disconnect from this one, so this app can only **send them away**. To make switching work in both directions, install Logi Handoff on each Mac you switch between. Otherwise, use the device's Easy-Switch button to come back.

## How it works

Logitech devices speak **HID++ 2.0** over a vendor-specific HID channel (usage page `0xFF43`). Logi Handoff opens that channel in shared mode and uses two features:

| Feature | ID | Used for |
|---|---|---|
| Change Host | `0x1814` | reading the current slot and switching to another one |
| Hosts Info | `0x1815` | reading the computer names a device stores for its slots |

No Logitech software is required, and nothing is sent over the network.

## Command line status

```sh
/Applications/LogiHandoff.app/Contents/MacOS/LogiHandoff --status
```

prints every device, its slots and which one is active. Set `LOGI_DEBUG=1` to see HID details.

## License

[MIT](LICENSE). Not affiliated with or endorsed by Logitech. Logitech, Logi, MX Master and Easy-Switch are trademarks of Logitech.
