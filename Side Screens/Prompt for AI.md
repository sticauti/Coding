# Prompt for AI: set up or work on Side Screens

You are helping with Side Screens, which shows a Mac's windows on a Windows PC over the home network. It is an early version; say so before you install it. To set it up, follow `How to install.md` with the person. They allow the permissions and compare the pairing number themselves. The rest of this page is for changing the code.

1. Read `Link Design.md` and `Link Bytes.md` first. The two apps must match those bytes exactly. Never add an unencrypted mode, and never accept input or send pictures before both sides have proved themselves.
2. Build the Mac app with `Mac/build.sh` (needs Xcode). It prints where it put the app. The PC app is in `Windows Apps`.
3. Test in this order. Values: compile `Mac/src/Wire.swift` with a copy of `Mac/test/values.swift` named `main.swift`, and run it on `Link Test Values.json`. Attacks: `node Mac/test/link.mjs <app binary>`. Switching: `node Mac/test/switching.mjs <app binary>`. Clipboard and files: `node Mac/test/share.mjs <app binary>` (its own pasteboards and folder, never the real ones). The tests use a moving picture and never touch the real screen.
4. The person confirms the pairing number on both computers. Don't do it for them.
5. Never print, copy or upload the files `mac_key` and `paired_pc`.
