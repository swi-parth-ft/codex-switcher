# Codex Switcher

Codex Switcher is a small, unofficial macOS menu bar utility for opening the
Codex experience in `ChatGPT.app` with separate local profiles. By default it
keeps one named profile window active; an opt-in setting allows different
profiles to run alongside one another in separate desktop app processes.

Each profile gets its own `CODEX_HOME` and Electron user-data directory. New
profiles start empty: the switcher does **not** copy `auth.json`, chat history,
archived sessions, or worktrees from `~/.codex`. Sign in separately the first
time each profile opens.

> **Experimental compatibility:** OpenAI's public environment-variable
> documentation currently lists `CODEX_HOME` for the CLI, IDE extension,
> app-server, and installers—not for the ChatGPT desktop app. This utility
> relies on observed desktop behavior that is not a published isolation
> contract. Verify it after every ChatGPT update and do not treat profiles as a
> security boundary. See the official
> [environment-variable reference](https://learn.chatgpt.com/docs/config-file/environment-variables#core-locations).

## Requirements

- macOS 14 or later
- the current ChatGPT desktop app, or the legacy standalone Codex app
- Swift 6 or an Xcode toolchain with Swift Package Manager

The switcher prefers `/Applications/ChatGPT.app`, then the legacy
`/Applications/Codex.app`, and finally asks Launch Services for the installed
app with OpenAI's desktop bundle identifier. Every candidate must have the
expected bundle identifier before it is used.

## Build and open

```sh
git clone https://github.com/swi-parth-ft/codex-switcher.git
cd codex-switcher
./build-app.sh
open "$HOME/Applications/Codex Switcher.app"
```

`build-app.sh` creates a fresh release bundle in both locations below and
validates its executable and property list before replacing the installed copy:

- `dist/Codex Switcher.app`
- `~/Applications/Codex Switcher.app`

## Create and use profiles

1. Open the key icon in the menu bar.
2. Choose **Add Profile**.
3. Enter a name and choose **Create and Open**.
4. Complete the ChatGPT/Codex sign-in for that profile.
5. Click a profile row to open it, or to focus it when it is already running.

Profile names are normalized to lowercase. They must contain 1–64 lowercase
letters, numbers, dots, underscores, or hyphens, must begin with a letter or
number, and cannot be `.` or `..`.

Profiles are stored under:

```text
~/.codex-profiles/<profile-name>/
├── home/                 # CODEX_HOME
└── electron-user-data/   # cookies and other app-local state
```

Each named process is started with all three isolation settings:

```text
CODEX_HOME=<profile-home>
CODEX_ELECTRON_USER_DATA_PATH=<profile-electron-user-data>
--user-data-dir=<profile-electron-user-data>
```

**Allow Multiple Windows** is a persistent setting and is off by default. With
it off, clicking a profile row keeps or opens that profile and asks the other
named profiles to quit. A normal default ChatGPT window is deliberately left
alone. Turning the setting off does not immediately close windows that are
already open; the next profile-row click converges the named profiles to one.

With **Allow Multiple Windows** on, clicking a profile row opens it alongside
the other named profiles. Clicking a profile that is already running focuses
its existing process instead of starting a duplicate. A close button appears
at the right of each running profile row only while this setting is on; it
targets that exact named process. Newly created profiles follow the currently
selected mode when **Create and Open** is chosen.

Before focusing or quitting, the switcher rechecks the process ID and launch
time, macOS user, app bundle, executable, and all three profile paths. Profile
process lifecycle operations are serialized both within the app and across
multiple Codex Switcher processes. If startup fails, a partial process is
closed only when it can still be proven to be the newly launched process for
that exact profile.

## Start at login

The recommended method is **Enable Launch at Login** in the menu bar window.
The app records the bundle it is actually running from and reports `launchctl`
failures instead of showing a false success state.

The equivalent script rebuilds the current checkout first, installs a fresh
bundle, and registers it. Because the job uses `RunAtLoad`, macOS may open the
switcher as soon as it is registered:

```sh
./install-autostart.sh
```

To unregister it:

```sh
./uninstall-autostart.sh
```

## Migrate old repo-local profiles

If an older checkout stored profiles in a sibling `.codex-profiles/` directory:

```sh
./migrate-profiles.sh
```

Migration never replaces an existing destination profile. It rejects unsafe
names and symbolic links, and tightens copied permissions. Migrated profiles
retain their existing contents; inspect old profiles first if they may contain
copied credentials or chat history.

## Security notes

- Profile separation is for convenience and accidental cross-account mixing;
  it is not a security boundary against other software running as your macOS
  user.
- Profile directories may contain login tokens and private conversations. Keep
  `~/.codex-profiles` private and do not commit or share it.
- The switcher does not upload data, download updates, or include third-party
  Swift package dependencies.
- This is a community utility, not an official OpenAI feature. ChatGPT desktop
  storage and launch behavior may change, requiring corresponding updates here.

## Troubleshooting

- **No supported app was found:** install or move ChatGPT to
  `/Applications/ChatGPT.app`; legacy `/Applications/Codex.app` is also
  recognized as a fallback.
- **Launch at login cannot be enabled:** run an installed app bundle from
  `/Applications` or `~/Applications`, not `swift run` or the raw executable.
- **A profile does not appear:** verify its name follows the rules above, then
  choose **Refresh**.
- **Running state is unavailable after upgrading:** close profile windows that
  were opened by an older switcher version and reopen them. Older processes do
  not contain the third isolation setting and are intentionally treated as an
  incomplete configuration.
- **Another switcher operation is in progress:** wait for the other Codex
  Switcher process to finish. While the requesting Codex Switcher remains open,
  a timed-out macOS launch keeps that profile locked until its late completion
  arrives. If you restart the switcher, confirm that no late profile window
  appeared before retrying the launch.

## License

MIT
