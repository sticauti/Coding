# PC Game Window

A change to Moonlight that shows a PC game in a borderless window in the middle of an ultrawide Mac screen. This is a personal tool and has no download. It is under Moonlight's GPL-3.0 licence.

You need a Mac with Apple silicon, Xcode, Homebrew, and a PC with Sunshine.

1. `brew install qtbase qtdeclarative qtsvg`
2. Get the source of https://github.com/moonlight-stream/moonlight-qt with its submodules, at commit `552bc3b`, in a folder whose path has no spaces.
3. Put `macos-universal.zip` from moonlight-qt-deps v27 into `libs/mac`.
4. Apply `mac-game-window.patch` with `git apply`.
5. In `app/Info.plist`, remove `LSSupportsGameMode` and `GCSupportsGameMode` and set `LSApplicationCategoryType` to `public.app-category.utilities`. The game runs on the PC, so the Mac doesn't need Game Mode and its menu bar item.
6. Run `qmake`, then `make`, then `macdeployqt` on the app, and sign it again with `codesign` afterwards.
7. Open it and pair it with Sunshine the way Moonlight explains.

Leave the game with Control + Command + Shift + Right Arrow.
