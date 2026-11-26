# clipclean

Copy a block from a terminal, paste it clean.

```
❯ ls -la  ✘ 1  4s  13:03          $ ls -la
total 0                      →     total 0
❯ echo hi                          $ echo hi
hi                                 hi
```

`clipclean` drops starship prompt decoration (nerd-font glyph lines, the right
prompt with exit status, duration and time), strips ANSI codes and dedents.
Text without a `❯ cmd` line is left untouched (exit 3), so code or `eza` output
copied from a browser is never mangled. A watcher runs it automatically on every
clipboard change: Hammerspoon on macOS, a `systemd --user` service on Linux.

`clipsend` is the write side: `cmd | clipsend` copies to the clipboard, and from
an SSH or Herdr session it uses OSC 52 so the text lands on the machine you are
sitting at.

## Install

```sh
git clone https://github.com/NetDevAutomate/clipclean.git
cd clipclean
./install.sh            # add --yes to skip the package/build prompts
./install.sh --check    # later: verify, change nothing
./install.sh --uninstall
```

Requires zsh and a `~/.zshrc` that autoloads `~/.config/zsh/functions/*`
(the installer tells you if yours does not).

| OS | Installs | Needs |
|---|---|---|
| macOS | `~/.hammerspoon/clipclean.lua`, `require` line in `init.lua` | Hammerspoon (installed via `brew install --cask hammerspoon` if missing). On its first launch macOS shows the Gatekeeper "Open?" dialog and Hammerspoon loads nothing until you click Open; then grant Accessibility for the hotkeys and run `./install.sh --check`. |
| Linux | `~/.local/bin/clipclean-watch`, `clipclean-watch.service` (enabled) | `xclip`, `x11-utils`; `clipnotify` is built from source into `~/.local/bin` (Ubuntu does not package it) |

The installer runs the installed function under `env -i` (no `LANG`), the same
environment launchd and systemd give the watchers, so a locale regression fails
the install instead of silently disabling the watcher.

## License

MIT, see [LICENSE](LICENSE).

## Layout

```
zsh/clipclean.macos    pbpaste/pbcopy backend
zsh/clipclean.linux    xclip/xsel first (works on GNOME Wayland via Xwayland), wl-clipboard fallback
zsh/clipsend           OSC 52 aware copy
macos/clipclean.lua    Hammerspoon pasteboard watcher; gated to Ghostty + Herdr frontmost
macos/init.lua         only used when ~/.hammerspoon/init.lua does not exist
linux/clipclean-watch  clipnotify → xclip -o → clipclean → xclip -i loop
linux/clipclean-watch.service
```

## Hotkeys and debugging (macOS)

`⌃⌥⌘C` toggles the watcher, `⌃⌥⌘V` cleans the clipboard now from any app.

```sh
hs -c 'print(clipclean.clean())'               # run once, true when it changed
hs -c 'local o,s,t,rc=hs.execute(clipclean.command,false); print("["..o.."]",rc)'
cat "$TMPDIR/hs-clipclean.err"                 # stderr of the last run
```

## Debugging (Linux)

```sh
journalctl --user -u clipclean-watch -f
CLIPCLEAN_WATCH_DEBUG=1 clipclean-watch        # foreground, prints skip reasons
```

## Known limits

- Linux has no frontmost-app gate (GNOME denies window introspection to
  unprivileged processes). The prompt-line guard is the only filter.
- NixOS and non-systemd desktops: run `clipclean-watch` from your session
  yourself; `clipnotify` is in nixpkgs.
- Both watchers are idempotent on already-clean text (clipclean exits 3).
