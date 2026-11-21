-- clipclean watcher
--
-- Whenever text lands on the clipboard while a terminal is the frontmost app,
-- run the zsh `clipclean` function over it (drops starship prompt lines, turns
-- "❯ cmd  ✘ 1  4s  13:03" into "$ cmd", strips ANSI, dedents) and write the
-- result back. Text copied from any other app is never touched, and clipclean
-- itself passes text through untouched (exit 3) when it holds no prompt line.
--
-- Because the clipboard lives on this Mac, this also covers SSH and Herdr
-- sessions: no more "paste, then Ctrl-D" on the remote.
--
-- Hotkeys:  ⌃⌥⌘C  toggle the watcher     ⌃⌥⌘V  clean the clipboard now (any app)

local M = {}

M.terminals = {
  ["com.mitchellh.ghostty"] = true,
  ["dev.herdr.app"] = true,
}

-- /bin/zsh -f: no rc files, so no oh-my-zsh startup cost. LANG must be UTF-8 for
-- BOTH pbpaste and zsh or clipclean's nerd-font glyph class fails with
-- "character not in range": Hammerspoon started by launchd at login has no LANG
-- at all, so export it for the whole pipeline (not just as a pbpaste prefix).
-- stderr goes to a file (never merged into stdout, which becomes the clipboard)
-- and is quoted in the log when a run fails.
M.errfile = os.getenv("TMPDIR") and (os.getenv("TMPDIR") .. "hs-clipclean.err") or "/tmp/hs-clipclean.err"
M.command = "export LANG=en_US.UTF-8; /usr/bin/pbpaste | /bin/zsh -fc "
  .. "'fpath=(~/.config/zsh/functions $fpath); autoload -Uz clipclean; clipclean' 2>'" .. M.errfile .. "'"

local function stderr()
  local f = io.open(M.errfile, "r")
  if not f then return "" end
  local s = f:read("a") or ""
  f:close()
  return (s:gsub("%s+$", ""))
end

M.enabled = true
M.log = hs.logger.new("clipclean", "info")

local last = nil -- what we wrote last; the watcher fires on our own write too

-- Run clipclean over the current clipboard. Returns true when it changed.
function M.clean(text)
  text = text or hs.pasteboard.getContents()
  if type(text) ~= "string" or text == "" then return false end

  local out, _, _, rc = hs.execute(M.command, false)
  if rc == 3 then return false end -- no prompt line: clipclean left it alone
  if rc ~= 0 or not out or out == "" then
    M.log.w("clipclean exited " .. tostring(rc) .. " with " .. (out == "" and "empty" or "no") .. " output: " .. stderr())
    return false
  end

  out = out:gsub("\n$", "") -- `print -r` adds one newline the interactive path doesn't
  if out == text then return false end

  last = out
  hs.pasteboard.setContents(out)
  return true
end

local function onChange(text)
  if not M.enabled or type(text) ~= "string" or text == last then return end
  local app = hs.application.frontmostApplication()
  if not app or not M.terminals[app:bundleID() or ""] then return end
  if M.clean(text) then hs.alert.show("clipclean ✓", 0.6) end
end

M.watcher = hs.pasteboard.watcher.new(onChange)
M.watcher:start()

function M.toggle()
  M.enabled = not M.enabled
  hs.alert.show("clipclean " .. (M.enabled and "on" or "off"))
end

hs.hotkey.bind({ "ctrl", "alt", "cmd" }, "c", M.toggle)
hs.hotkey.bind({ "ctrl", "alt", "cmd" }, "v", function()
  hs.alert.show(M.clean() and "clipclean ✓" or "clipclean: nothing to do", 0.8)
end)

return M
