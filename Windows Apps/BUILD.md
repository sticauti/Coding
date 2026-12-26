# Windows apps: Game Center 3.1, Mac Side Screens 3.1.1, Nebula 2.1

- `apps/game`, `apps/mac`, `apps/nebula`: one app each. `apps/shared`: code used by all three, including the installer (`src/setup.rs`).
- Needs Rust for Windows (MSVC) and the Windows SDK. Run `cargo fetch` in `apps` once to download the crates.
- Installers: `apps/package.ps1` (add `-Test` to run the tests first). They land in `out/installers`. The script stops if one holds your user name, PC name or a user folder path.
- An app is its own installer: the same program, named "... Setup". `--quiet` asks nothing. `--uninstall` removes it. `--test <folder>` stays inside that folder.
- Installs to `%LOCALAPPDATA%\<app>` for one user, without administrator rights, with a Start menu entry and an entry in Windows' installed apps.
- `scripts` holds measuring and checking scripts. Their paths point at the PC they were written on.
