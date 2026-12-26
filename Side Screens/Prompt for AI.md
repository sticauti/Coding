# Prompt for AI: work on Side Screens

You are helping with Side Screens, which shows a Mac's windows on a Windows PC over the home network. It is unfinished; don't install it for someone as if it were ready.

1. Read `Link Design.md` and `Link Bytes.md` first. The two apps must match those bytes exactly. Never add an unencrypted mode, and never accept input or send pictures before both sides have proved themselves.
2. Build the Mac app with `Mac/build.sh` (needs Xcode). It prints where it put the app. The PC app is in `Windows Apps`.
3. Test in this order. Values: compile `Mac/src/Wire.swift` with a copy of `Mac/test/values.swift` named `main.swift`, and run it on `Link Test Values.json`. Attacks: `node Mac/test/link.mjs <app binary>`. Switching: `node Mac/test/switching.mjs <app binary>`. The tests use a moving picture and never touch the real screen.
4. The person confirms the pairing number on both computers. Don't do it for them.
5. Never print, copy or upload the files `mac_key` and `paired_pc`.
