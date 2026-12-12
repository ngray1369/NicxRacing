# Installing Nicx Racing

Nicx Racing (Street Race Creator) is a VISE script mod. You build your own street races by driving a route and
dropping checkpoints, then race them against the clock. A **Racing** app on the phone lists your races and records.

## Requirements

- **The game on build 1.0.2.1.** VISE only supports this build.
- **VODKA**, the game launcher that loads VISE. It installs to `%LOCALAPPDATA%\VODKA`.
- **VISE 0.4.0 or newer**, installed into the VODKA folder. Nicx Racing uses the script libraries that come with
  VISE (`game_ui`, `vise_helpers`, `math_helpers`, `phone_app`, `ui_kit`), so you don't need to install anything
  else.
- **Optional: VISE with the Ober additions**, for the Racing icon on the phone's home screen (see
  [The phone icon](#the-phone-icon) below). Without it the mod works fully, and you open the Racing app from its
  **RB** prompt or with **F3** instead.

## Install

1. Install VODKA and VISE if you haven't already, and start the game once to check that VISE loads. `vise.log`
   appears in the VODKA folder.
2. Download `NicxRacing-vX.Y.Z.zip` from the latest release on the
   [Releases page](https://github.com/ngray1369/NicxRacing/releases/latest), then extract it. (Or, for the latest
   unreleased code, click **Code → Download ZIP** on the repository page.)
3. Copy the contents of the extracted folder into VISE's `scripts` folder:

   ```
   %LOCALAPPDATA%\VODKA\scripts
   ```

   When you're done, the folder should contain:

   ```
   scripts\
     street_race_creator.luau      <- the launcher VISE starts
     lib\
       racing\                     <- the mod itself (code, fonts, sounds, icon)
       game_ui.luau ...            <- VISE's own libraries, already there
   ```

   `street_race_creator.luau` must sit directly in `scripts\`. VISE only starts scripts in that folder; everything
   else loads from `lib\racing\`. Don't rename it either, because your saved races are stored under that name.
   (With **Code → Download ZIP**, everything is inside a `NicxRacing-main` folder: copy what's inside it, not the
   folder itself, and you can leave out the `.md` files.)
4. Start the game from VODKA and load a save. `vise.log` should show
   `street_race: ready: N saved races (F2 opens the menu)`.

Or from PowerShell, with the release zip in your Downloads folder (change the version to match):

```powershell
Expand-Archive -Force "$env:USERPROFILE\Downloads\NicxRacing-v1.1.0.zip" "$env:LOCALAPPDATA\VODKA\scripts"
```

## Controls

| Key | Action |
| --- | --- |
| **F2** | Open or close the race menu (races, records, laps, creator, settings) |
| **F3** | Open the menu on the race list; with the phone up, open the Racing app |
| Arrows / D-pad | Move in the menu; left and right change a value |
| Enter / A | Pick |
| Backspace / B | Back |
| **]** | Add a checkpoint (creator) |
| **[** | Undo the last checkpoint (creator) |
| **;** | Switch between sprint and circuit (creator) |
| **'** | Save the race (creator) |
| **Home** | Restart / race again |
| **End** | Abort the race, or cancel the creator |

On the phone, the Racing app opens from its **RB** prompt beside the phone's own prompts, from **F3**, or from its
icon on the home screen (see below).

## The phone icon

On stock VISE the Racing app has no icon on the phone's home screen: VISE 0.4.0 draws custom app icons blank, so the
mod leaves the icon off and uses the RB prompt instead.

On **VISE with the Ober additions** (from [armaku-mods/VISE](https://github.com/armaku-mods/VISE/releases/latest),
the build Ober Driver uses), the mod detects it automatically and adds a **Racing** tile with its own icon
(`lib/racing/icons/racing_icon.png`). Its name shows in the bar under the grid when you highlight it. You don't
need to change any setting.

Before installing that build:

- It's a third-party fork of VISE and replaces `vise_core.dll`. Back up `vise_core.dll` and `vise-bundle.json` from
  the VODKA folder first.
- Updating VISE from anywhere else later removes the additions. The mod then falls back to the RB prompt.
- If you also use **Ober Driver**, it removes other mods' phone tiles when it loads, so the Racing tile can disappear
  until the racing mod reloads. The RB prompt and F3 still work.

To check the icon in `vise.log`, look for `icon picture … loaded for the Racing icon` and
`Racing icon added to the phone (… our picture …)`.

## Updating

Copy the new files over the old ones, the same way you installed them. Your races and settings are kept: they're
stored in `scripts\.data\street_race_creator.json`, which the download doesn't include.

If the game is running, VISE reloads the mod when `street_race_creator.luau` changes.

## Uninstall

Delete these:

- `scripts\street_race_creator.luau`
- `scripts\lib\racing\`
- `scripts\.data\street_race_creator.json` (your saved races and records; keep it if you might reinstall)

## Troubleshooting

- **Nothing happens on F2.** Check `vise.log` for lines starting with `street_race:`. If there are none, the
  launcher isn't in `scripts\` directly, or VISE didn't load. Check that the log starts with
  `vise_core bootstrap started`.
- **Errors about a missing `racing/...` module.** The `lib\racing\` folder is missing or in the wrong place. It must be
  `scripts\lib\racing\`, not `scripts\NicxRacing-main\lib\racing\`.
- **No Racing icon on the phone.** This is expected on stock VISE; use RB or F3. On the Ober build, send the lines
  starting with `street_race: phone app:` from `vise.log` with your report.
