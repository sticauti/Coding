# Install Side Screens

Side Screens shows your Mac's windows on a Windows PC, on the left and right of a game, over your home network.

**Early version.** It works on its maker's own two computers. Two AI reviews found no way in for a stranger on the network, but no independent person has checked it yet. Sleep and wake are not tested.

You need a Mac with Apple silicon and macOS 15 or newer, a Windows 11 PC, and both on the same home network. A cable is best.

1. Mac: open `Installer/SideScreens-2.0.dmg`, drag **Side Screens** to Applications and open it. Allow **Screen Recording**, **Accessibility** and **Local Network** when it asks. They let it show your windows, use your mouse and keyboard there, and be found by the PC.
2. PC: run `Installer/Mac Side Screens Setup 3.2.2.exe`. If Windows shows a blue "Windows protected your PC" message, click **More info**, then **Run anyway**. Windows shows this for new apps it doesn't know yet.
3. Mac: the pairing window opens by itself. If it closed, open Side Screens again.
4. PC: open Mac Side Screens, choose **Pair** and pick your Mac.
5. Both show a six-digit number. If they are exactly the same, confirm on the Mac first, then on the PC. You have five minutes, and you only do this once.

**Stop trusting a PC:** choose Forget This PC in the menu bar.

**Remove it:** quit it from the menu bar and drag it to the Trash. On the PC, use Settings > Apps > Installed apps.

## Optional settings
Small text files in `~/Library/Application Support/Side Screens`:
- `switch_keyboard`: vendor and product of a keyboard on a USB switch, in hex, such as `1234:abcd`. The windows then move to the PC only when that keyboard leaves the Mac.
- `switch_monitor`: vendor of the monitor in hex. The windows then move only while it is connected.
- `left_app`, `right_app`: the app that should open on that side, by its id, such as `com.spotify.client`.
