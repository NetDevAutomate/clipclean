#!/usr/bin/env bash
# install.sh - install clipclean (+ clipsend and the automatic clipboard watcher)
# on macOS or Linux. Idempotent: re-run after editing the payload files.
#
#   ./install.sh                install or update everything for this OS
#   ./install.sh --check        verify the installation, change nothing
#   ./install.sh --uninstall    remove everything this script installed
#   ./install.sh --no-watcher   zsh functions only (no Hammerspoon / systemd unit)
#   ./install.sh --yes          do not ask before installing packages / building
#
# What gets installed
#   both   ~/.config/zsh/functions/clipclean   (OS-specific variant)
#          ~/.config/zsh/functions/clipsend
#   macOS  ~/.hammerspoon/clipclean.lua  + a require line in ~/.hammerspoon/init.lua
#          (Hammerspoon itself via `brew install --cask hammerspoon` if missing)
#   Linux  ~/.local/bin/clipclean-watch
#          ~/.config/systemd/user/clipclean-watch.service  (enabled + started)
#          clipnotify built from source into ~/.local/bin if not on PATH
#
# Written for bash 3.2 (macOS /bin/bash): no arrays-of-arrays, no ${var,,}.
# shellcheck disable=SC2015,SC2016  # ok/fail always return 0, so `A && ok || fail` is safe; zsh -c strings are deliberately single-quoted
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
os="$(uname -s)"
mode=install
watcher=1
yes=0
for arg in "$@"; do
  case "$arg" in
    --check) mode=check ;;
    --uninstall) mode=uninstall ;;
    --no-watcher) watcher=0 ;;
    --yes|-y) yes=1 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

fn_dir="$HOME/.config/zsh/functions"
bin_dir="$HOME/.local/bin"
unit_dir="$HOME/.config/systemd/user"
hs_dir="$HOME/.hammerspoon"
hs_require='clipclean = require("clipclean")'
clipnotify_repo="https://github.com/cdown/clipnotify"
clipnotify_ref="master"

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m✗\033[0m %s\n' "$*"; failures=$((failures + 1)); }
info() { printf '%s\n' "$*"; }
failures=0

confirm() {
  # confirm "question"  -> 0 when --yes or the user answers y
  [ "$yes" = 1 ] && return 0
  if [ ! -t 0 ]; then warn "non-interactive and no --yes: skipping \"$1\""; return 1; fi
  printf '%s [y/N] ' "$1"; read -r reply
  case "$reply" in y|Y|yes) return 0 ;; *) return 1 ;; esac
}

# install_file SRC DEST [mode]: copy only when different, report either way.
install_file() {
  local src="$1" dest="$2" perm="${3:-644}"
  mkdir -p "$(dirname "$dest")"
  if [ -f "$dest" ] && cmp -s "$src" "$dest"; then
    ok "$dest (unchanged)"
  else
    cp "$src" "$dest"
    ok "$dest"
  fi
  chmod "$perm" "$dest"
}

remove_file() {
  if [ -e "$1" ]; then rm -f "$1"; ok "removed $1"; fi
}

# backup_if_changed DEST SRC: keep a dated copy of a DEST we are about to replace.
backup_if_changed() {
  if [ -f "$1" ] && ! cmp -s "$1" "$2"; then
    cp "$1" "$1.bak-$(date +%Y%m%d)"
    ok "backed up $1 -> $1.bak-$(date +%Y%m%d)"
  fi
}

case "$os" in
  Darwin) variant="$here/zsh/clipclean.macos" ;;
  Linux)  variant="$here/zsh/clipclean.linux" ;;
  *) echo "unsupported OS: $os" >&2; exit 1 ;;
esac
for f in "$variant" "$here/zsh/clipsend"; do
  [ -f "$f" ] || { echo "payload missing: $f (run from the clipclean checkout)" >&2; exit 1; }
done

# --- self-test of the zsh function --------------------------------------------
# Runs the *installed* function under `env -i` (no LANG, like launchd/systemd)
# so a locale regression shows up here rather than in a silent watcher.
selftest_function() {
  local zsh out rc
  zsh="$(command -v zsh || true)"
  [ -n "$zsh" ] || { fail "zsh not found; the functions are zsh"; return; }
  [ -f "$fn_dir/clipclean" ] || { fail "$fn_dir/clipclean missing"; return; }
  [ -f "$fn_dir/clipsend" ]  || { fail "$fn_dir/clipsend missing"; return; }

  out="$(printf '❯ ls -la  ✘ 1  4s  13:03\ntotal 0\n' \
    | env -i HOME="$HOME" PATH=/usr/bin:/bin "$zsh" -fc \
      'fpath=(~/.config/zsh/functions $fpath); autoload -Uz clipclean; clipclean' 2>&1)" && rc=0 || rc=$?
  if [ "$rc" = 0 ] && [ "$out" = "$(printf '$ ls -la\ntotal 0')" ]; then
    ok "clipclean cleans a transcript (no-LANG environment)"
  else
    fail "clipclean transcript test: rc=$rc output: $out"
  fi

  printf '  code\n    more\n' \
    | env -i HOME="$HOME" PATH=/usr/bin:/bin "$zsh" -fc \
      'fpath=(~/.config/zsh/functions $fpath); autoload -Uz clipclean; clipclean' >/dev/null 2>&1 && rc=0 || rc=$?
  if [ "$rc" = 3 ]; then
    ok "clipclean leaves non-transcript text alone (exit 3)"
  else
    fail "clipclean guard test: expected exit 3, got $rc"
  fi

  # The functions are only useful if the interactive shell autoloads them.
  if "$zsh" -ic 'whence -w clipclean clipsend' 2>/dev/null | grep -q 'clipclean: function' \
     && "$zsh" -ic 'whence -w clipsend' 2>/dev/null | grep -q 'clipsend: function'; then
    ok "interactive zsh autoloads clipclean and clipsend"
  else
    warn "interactive zsh does not autoload $fn_dir; add to ~/.zshrc:"
    warn "  fpath=(~/.config/zsh/functions \$fpath); autoload -Uz ~/.config/zsh/functions/*(:t)"
  fi
}

# --- macOS ----------------------------------------------------------------------
install_macos_watcher() {
  if [ ! -d /Applications/Hammerspoon.app ] && [ ! -d "$HOME/Applications/Hammerspoon.app" ]; then
    if command -v brew >/dev/null && confirm "Hammerspoon is not installed. brew install --cask hammerspoon?"; then
      brew install --cask hammerspoon
    else
      warn "Hammerspoon missing; watcher files installed but inactive"
    fi
  fi
  install_file "$here/macos/clipclean.lua" "$hs_dir/clipclean.lua"

  if [ ! -f "$hs_dir/init.lua" ]; then
    install_file "$here/macos/init.lua" "$hs_dir/init.lua"
  else
    grep -q 'require("hs.ipc")' "$hs_dir/init.lua" \
      || { printf '\nrequire("hs.ipc") -- backs the `hs` CLI\n' >>"$hs_dir/init.lua"; ok "init.lua: added hs.ipc"; }
    grep -qF "$hs_require" "$hs_dir/init.lua" \
      || { printf '\n%s\n' "$hs_require" >>"$hs_dir/init.lua"; ok "init.lua: added clipclean require"; }
  fi

  if pgrep -xq Hammerspoon; then
    if command -v hs >/dev/null; then
      hs -c 'hs.reload()' >/dev/null 2>&1 || true   # the CLI prints port noise on reload
      ok "Hammerspoon reloaded"
    else
      warn "Hammerspoon running but no \`hs\` CLI: reload from the menu bar icon"
    fi
  elif [ -d /Applications/Hammerspoon.app ] || [ -d "$HOME/Applications/Hammerspoon.app" ]; then
    open -a Hammerspoon && ok "Hammerspoon started (grant Accessibility when asked: the hotkeys need it)"
  fi
}

# hs blocks forever while Hammerspoon has not loaded its config (first launch of a
# brew-installed app sits behind the Gatekeeper "Open?" dialog). macOS has no
# `timeout`, so poll a background hs for up to 10 s.
hs_call() {
  local out rc=0 i=0
  out="$(mktemp)"
  hs -c "$1" >"$out" 2>/dev/null &
  local pid=$!
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; rc=124; else wait "$pid" || rc=$?; fi
  cat "$out"; rm -f "$out"
  return "$rc"
}

check_macos_watcher() {
  [ -f "$hs_dir/clipclean.lua" ] && ok "$hs_dir/clipclean.lua" || fail "$hs_dir/clipclean.lua missing"
  grep -qF "$hs_require" "$hs_dir/init.lua" 2>/dev/null && ok "init.lua requires clipclean" || fail "init.lua lacks: $hs_require"
  pgrep -xq Hammerspoon && ok "Hammerspoon running" || fail "Hammerspoon not running"
  if command -v hs >/dev/null && pgrep -xq Hammerspoon; then
    local raw state rc=0
    raw="$(hs_call 'print(clipclean and clipclean.watcher and tostring(clipclean.watcher:running()) or "unloaded")')" || rc=$?
    state="$(printf '%s\n' "$raw" | tail -1)"
    if [ "$rc" = 124 ] || [ -z "$state" ]; then
      fail "Hammerspoon is running but has not loaded its config: on a first launch click Open in the macOS dialog on that Mac, then run ./install.sh --check"
    else
      [ "$state" = "true" ] && ok "pasteboard watcher running" || fail "watcher state: $state (hs -c 'hs.reload()', then check the Console)"
    fi
  fi
}

uninstall_macos_watcher() {
  remove_file "$hs_dir/clipclean.lua"
  if [ -f "$hs_dir/init.lua" ] && grep -qF "$hs_require" "$hs_dir/init.lua"; then
    # BSD sed: -i needs a (possibly empty) backup suffix argument
    sed -i '' "/^clipclean = require(\"clipclean\")$/d" "$hs_dir/init.lua"
    ok "init.lua: removed clipclean require"
  fi
  pgrep -xq Hammerspoon && command -v hs >/dev/null && { hs -c 'hs.reload()' >/dev/null 2>&1 || true; }
}

# --- Linux ------------------------------------------------------------------------
apt_install() {
  command -v apt-get >/dev/null || { warn "no apt-get; install yourself: $*"; return 1; }
  confirm "sudo apt-get install -y $*?" || return 1
  sudo apt-get install -y "$@"
}

ensure_clipnotify() {
  command -v clipnotify >/dev/null && { ok "clipnotify: $(command -v clipnotify)"; return 0; }
  info "clipnotify is not packaged on recent Ubuntu; building from $clipnotify_repo"
  local need=""
  for c in git make cc; do command -v "$c" >/dev/null || need=1; done
  [ -z "$need" ] || apt_install build-essential git || return 1
  # headers: Debian/Ubuntu names; on other distros install libX11 + libXfixes dev packages by hand
  if [ ! -f /usr/include/X11/extensions/Xfixes.h ]; then apt_install libx11-dev libxfixes-dev || return 1; fi
  local tmp; tmp="$(mktemp -d)"
  git clone -q --depth 1 --branch "$clipnotify_ref" "$clipnotify_repo" "$tmp/clipnotify"
  make -C "$tmp/clipnotify" >/dev/null
  mkdir -p "$bin_dir"
  install -m 755 "$tmp/clipnotify/clipnotify" "$bin_dir/clipnotify"
  rm -rf "$tmp"
  ok "built $bin_dir/clipnotify"
}

install_linux_watcher() {
  local missing=""
  for c in xclip xprop timeout; do command -v "$c" >/dev/null || missing="$missing $c"; done
  if [ -n "$missing" ]; then
    # xprop -> x11-utils, xclip -> xclip, timeout -> coreutils (always present)
    apt_install xclip x11-utils || warn "missing:$missing (the watcher will not start without them)"
  fi
  ensure_clipnotify || warn "clipnotify unavailable; the watcher will not start"

  install_file "$here/linux/clipclean-watch" "$bin_dir/clipclean-watch" 755
  install_file "$here/linux/clipclean-watch.service" "$unit_dir/clipclean-watch.service"

  if command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1; then
    systemctl --user daemon-reload
    systemctl --user enable --now clipclean-watch.service
    # restart picks up a changed script; harmless when it was just started
    systemctl --user restart clipclean-watch.service
    sleep 1
    systemctl --user is-active --quiet clipclean-watch.service \
      && ok "clipclean-watch.service active" \
      || fail "clipclean-watch.service not active: journalctl --user -u clipclean-watch -n 20"
  else
    warn "no systemd user manager here; run $bin_dir/clipclean-watch from your session yourself"
  fi
}

check_linux_watcher() {
  for c in clipnotify xclip xprop; do
    command -v "$c" >/dev/null && ok "$c: $(command -v "$c")" || fail "$c not found"
  done
  [ -x "$bin_dir/clipclean-watch" ] && ok "$bin_dir/clipclean-watch" || fail "$bin_dir/clipclean-watch missing"
  [ -f "$unit_dir/clipclean-watch.service" ] && ok "$unit_dir/clipclean-watch.service" || fail "unit file missing"
  if command -v systemctl >/dev/null; then
    systemctl --user is-enabled --quiet clipclean-watch.service 2>/dev/null && ok "unit enabled" || fail "unit not enabled"
    systemctl --user is-active --quiet clipclean-watch.service 2>/dev/null && ok "unit active" || fail "unit not active"
  fi
  [ -n "${DISPLAY:-}" ] || warn "DISPLAY unset in this shell (fine over ssh; the unit gets it from the session)"
}

uninstall_linux_watcher() {
  if command -v systemctl >/dev/null && [ -f "$unit_dir/clipclean-watch.service" ]; then
    systemctl --user disable --now clipclean-watch.service 2>/dev/null || true
    ok "clipclean-watch.service stopped and disabled"
  fi
  remove_file "$unit_dir/clipclean-watch.service"
  command -v systemctl >/dev/null && systemctl --user daemon-reload 2>/dev/null || true
  remove_file "$bin_dir/clipclean-watch"
  # clipnotify is left in place: it is a generic tool and cheap to keep
}

# --- main ---------------------------------------------------------------------------
case "$mode" in
  install)
    info "clipclean: installing on $os"
    backup_if_changed "$fn_dir/clipclean" "$variant"
    backup_if_changed "$fn_dir/clipsend" "$here/zsh/clipsend"
    install_file "$variant" "$fn_dir/clipclean"
    install_file "$here/zsh/clipsend" "$fn_dir/clipsend"
    [ "$watcher" = 1 ] && case "$os" in
      Darwin) install_macos_watcher ;;
      Linux)  install_linux_watcher ;;
    esac
    info "clipclean: verifying"
    selftest_function
    [ "$watcher" = 1 ] && case "$os" in
      Darwin) check_macos_watcher ;;
      Linux)  check_linux_watcher ;;
    esac
    ;;
  check)
    info "clipclean: checking $os installation"
    selftest_function
    [ "$watcher" = 1 ] && case "$os" in
      Darwin) check_macos_watcher ;;
      Linux)  check_linux_watcher ;;
    esac
    ;;
  uninstall)
    info "clipclean: uninstalling from $os"
    case "$os" in
      Darwin) uninstall_macos_watcher ;;
      Linux)  uninstall_linux_watcher ;;
    esac
    remove_file "$fn_dir/clipclean"
    remove_file "$fn_dir/clipsend"
    ;;
esac

if [ "$failures" -gt 0 ]; then
  printf '\n%d check(s) failed\n' "$failures" >&2
  exit 1
fi
[ "$mode" = install ] && info "done. Copy a '❯ cmd' transcript from a terminal; it is cleaned on the clipboard automatically."
exit 0
