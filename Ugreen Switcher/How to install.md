# Ugreen Switcher

One press of a USB switch moves the keyboard between a Mac and a PC, and the monitor follows. This is a personal tool, made for one keyboard and one Samsung smart monitor. It needs changes before it works with others.

It only notices that the keyboard connects or disconnects. It never opens the keyboard, so it can't see keys, and it needs no special permission.

You need the keyboard on the USB switch, the monitor connected to both computers and added to SmartThings, and Node.js.

1. Put `KeyboardSwitch.swift` in `~/.local/share/mon-switch`.
2. In its `st` folder, run `npm install @smartthings/cli`, then sign in with `npx smartthings devices`. The sign-in happens in your browser.
3. Save the monitor's device id from that list in a file named `monitor-id`.
4. In the Swift file, set `vendor` and `product` to your keyboard's (System Information > USB), the monitor maker in `monitorHere`, and the two input names in `set`.
5. Build it: `swiftc -O KeyboardSwitch.swift -o KeyboardSwitch`.
6. Try it without touching the monitor: `./KeyboardSwitch --test`, then type `off` and `on`.
7. Start it at login with a LaunchAgent that runs the built file.

**Remove it:** unload and delete the LaunchAgent, then delete the folder.
