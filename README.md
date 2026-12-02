# Prevent Sleep

A menu bar app that keeps your Mac awake with the lid closed. Click the icon to turn it on or off.

## Usage

- **Left-click** the menu bar icon to toggle. 💤 moon = normal sleep, ☕ cup = staying awake with the lid closed.
- **Right-click** (or Option-click) for the menu:
  - **Prevent Sleep For…**: 15 minutes to 8 hours, then switches itself off
  - **Auto-off at Low Battery**: restores normal sleep on battery at 10/20/30/50% (default 20%)
  - **Launch at Login**
  - **Quit**: also restores normal sleep, so the Mac is never left stuck awake

The app also notices if the setting is changed from Terminal and updates its icon.

## Install

Download `PreventSleep-macOS.zip` from the latest release, unzip it and move `PreventSleep.app` to `/Applications`. The build isn't notarised, so the first time you open it, right-click it and choose Open.

Or build it yourself (needs the Xcode command line tools, Apple Silicon):

```sh
./build.sh   # builds build/PreventSleep.app and copies it into /Applications
```

## How it works

Closing the lid sleeps the Mac no matter what `caffeinate` says. The only switch that overrides it is `pmset -a disablesleep 1`, which needs root.

The first time you turn it on, macOS asks for your admin password once. The app then installs `/etc/sudoers.d/preventsleep`, which lets your user run exactly two commands without a password:

```
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

The file is checked with `visudo` before it is installed. To remove it:

```sh
sudo rm /etc/sudoers.d/preventsleep
```

## Notes

- A closed laptop in a bag with sleep disabled gets warm and drains its battery, so keep the low-battery cut-off on.
- If the app crashes while active, sleep stays disabled until you toggle it again or run `sudo pmset -a disablesleep 0`.

## License

Copyright © 2026 Daniel Grayling. All rights reserved. This is proprietary software: see [LICENSE](LICENSE). It is provided as is, without warranty, and the author accepts no liability for its use.

Keeping a Mac awake with the lid closed can make it run hot and drain the battery. Keep it ventilated and don't leave it running in a bag.
