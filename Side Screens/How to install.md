# Install Side Screens

Side Screens shows your Mac's windows on a Windows PC, on the left and right of a game, over your home network.

**It isn't ready for others yet.** The new encrypted link is still being tested, so there is no download. This page is how it will work.

You need a Mac with Apple silicon and macOS 15 or newer, a Windows 11 PC, and both on the same home network. A cable is best.

1. Mac: drag **Side Screens** to Applications and open it. Allow **Screen Recording**, **Accessibility** and **Local Network** when it asks. They let it show your windows, use your mouse and keyboard there, and be found by the PC.
2. PC: run the **Mac Side Screens** installer.
3. Mac: click the wide-screen icon in the menu bar and choose **Pair a PC**.
4. PC: open Mac Side Screens, choose **Pair** and pick your Mac.
5. Both show a six-digit number. If they are exactly the same, confirm on **both**. You only do this once.

**Stop trusting a PC:** choose Forget This PC in the menu bar.

**Remove it:** quit it from the menu bar and drag it to the Trash. On the PC, use Settings > Apps > Installed apps.

## Optional settings
Small text files in `~/Library/Application Support/Side Screens`:
- `switch_keyboard`: vendor and product of a keyboard on a USB switch, in hex, such as `1234:abcd`. The windows then move to the PC only when that keyboard leaves the Mac.
- `switch_monitor`: vendor of the monitor in hex. The windows then move only while it is connected.
- `left_app`, `right_app`: the app that should open on that side, by its id, such as `com.spotify.client`.
