# Codex Switcher

Codex Switcher is a small macOS menu bar app for switching between isolated
Codex profiles.

It is built for people who use multiple Codex accounts and want a faster way to
jump between them without manually swapping files or re-logging every time.

## What It Does

- discovers profiles from `~/.codex-profiles`
- quits the current Codex app before switching
- seeds a new profile from `~/.codex` when needed
- imports local Codex chats and project state once for new profiles
- relaunches Codex with a profile-specific `CODEX_HOME`
- uses a separate Electron `--user-data-dir` per profile
- supports auto-start at login

## How Profiles Work

Each profile lives under:

```sh
~/.codex-profiles/<profile-name>/
```

Each profile contains:

- `home/` for `CODEX_HOME`
- `electron-user-data/` for app-local cookies, local storage, and session data

## Requirements

- macOS 14+
- Codex installed at `/Applications/Codex.app`
- Swift 6 / Xcode toolchain with SwiftPM support

## Build

```sh
git clone <your-repo-url>
cd CodexSwitcher
./build-app.sh
open "$HOME/Applications/Codex Switcher.app"
```

The build script creates:

- `dist/Codex Switcher.app`
- `~/Applications/Codex Switcher.app`

## Start At Login

```sh
./install-autostart.sh
```

To remove it later:

```sh
./uninstall-autostart.sh
```

## Migrating Older Local Profiles

If you previously stored profiles in a repo-local `.codex-profiles/` folder:

```sh
./migrate-profiles.sh
```

## Notes

- This is a community utility, not an official Codex feature.
- The app assumes Codex stores auth in `~/.codex` and can be launched with a
  custom `CODEX_HOME` plus custom Electron user-data directory.
- If Codex changes its auth or local storage behavior, this tool may need
  updates.

## License

MIT
