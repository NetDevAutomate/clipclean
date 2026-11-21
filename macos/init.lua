-- Hammerspoon entry point (installed by clipclean/install.sh when none existed).
-- Reload after edits: `hs -c 'hs.reload()'` (or the menu bar icon > Reload Config).

require("hs.ipc") -- backs the `hs` CLI (brew links it to /opt/homebrew/bin/hs)
hs.autoLaunch(true)
hs.menuIcon(true)

clipclean = require("clipclean")

hs.alert.show("Hammerspoon loaded", 0.8)
