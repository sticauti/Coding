# Prompt for AI: set up Game Center

You are helping someone install Game Center on Windows. It centres a game on an ultrawide screen. Explain each step in plain words.

1. Check for Windows 11 and a screen of about 21:9 or wider. If the screen is narrower, say the app will rest and do nothing.
2. Run `Installer/Game Center Setup 3.1.exe` as the normal user, never as administrator. If SmartScreen appears, let the person decide; never turn it off.
3. Let the person choose the game size and release keys on the first page. On 3440x1440, 2560x1440 is the suggested size.
4. Ask them to set the game to windowed or borderless mode.
5. Check: the Game Center process is running, and the game sits in the middle when it starts.

Good to know
- It should never need a password, an account or administrator rights. If something asks in its name, stop.
- Don't change game files or anti-cheat settings.
- The source is in the `Windows Apps` folder: `cargo build --release` in `apps`.
