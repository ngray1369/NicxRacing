-- Street Race Creator: launcher.
--
-- The racing mod lives in scripts/lib/racing/ (VISE only starts scripts that
-- sit directly in scripts/, so this file starts it). Keep this file's name:
-- saved races and settings are stored under it (scripts/.data).
--
-- VISE reloads a script when this file changes, not when a file in lib/ does:
-- after editing the racing files with the game running, bump the number below.
-- revision 66

require("racing/street_race_creator")
