# Installing Build Advisor

## What is in this folder
| File | What it is |
|---|---|
| `BuildAdvisor.pak` | The mod. The only file the game needs. |
| `INSTALL.md` | This file. |
| `Handbook.html` | The player handbook: install, the marks in the game menus, the advisor window, all builds, settings, FAQ. Open it in any browser; it works offline. |
| `Media/` | Banner, thumbnail, logo marks and a screenshot, for sharing or a mod page. The game does not need them. |

`Media/` holds:
- `BuildAdvisor_banner_1920x1080.png`, `BuildAdvisor_thumbnail_1024.png`
- `BuildAdvisor_mark_128.png`, `BuildAdvisor_mark_64.png`, `BuildAdvisor_wordmark.png`
- `Screenshot_1_advisor_window_F7.jpg`

## Requirements
- Baldur's Gate 3 (Patch 8).
- [BG3 Script Extender](https://github.com/Norbyte/bg3se). It is a separate project and is not included;
  [BG3 Mod Manager](https://github.com/LaughingLeader/BG3ModManager) installs it in one click.
- **The stars and outlines in the game's menus need Script Extender v33 or newer.** On v32 the advisor window (F7)
  works. The normal release is v33 or newer; an older Script Extender updates itself when the game starts.
- Game language English for the in-menu marks (the advisor window works in any language).

## Install with BG3 Mod Manager
1. Install Script Extender: in BG3 Mod Manager choose *Tools > Download and Extract the Script Extender*.
2. Drag `BuildAdvisor.pak` into BG3 Mod Manager (or *File > Import Mod*).
3. Move Build Advisor to the active mods list, then *Save Load Order* and *Export Load Order to Game*.
4. Start the game. If a *Mod Verification* dialog lists Build Advisor, tick it and choose Start Game.

With ImpUI (ImprovedUI) or another mod that replaces the level-up screen, put Build Advisor below it in the load order;
otherwise the rainbow outlines can be missing.

## Install by hand
1. Install Script Extender.
2. Copy `BuildAdvisor.pak` to `%LOCALAPPDATA%\Larian Studios\Baldur's Gate 3\Mods\`.
3. Enable it in the load order (a mod manager is the safe way to edit `modsettings.lsx`).

## Linux and Steam Deck (untested)
**Nobody has tested Build Advisor on Linux or a Steam Deck yet.** These notes say what should differ when the game
runs through Steam's Proton; points marked *(unverified)* are the least certain. If you try it, please report what
worked and what did not in [this issue](https://github.com/md12ol/LootAdvisor/issues/80).

- **Script Extender** loads under Proton only with this Steam launch option (game *Properties > General > Launch
  Options*): `WINEDLLOVERRIDES="DWrite=n,b" %command%`. The game's `bin` folder (where Script Extender goes)
  is inside the game's install folder: Steam *Manage > Browse local files*.
- **The game's user-data folder** (Windows `%LOCALAPPDATA%\Larian Studios\Baldur's Gate 3\`) is inside the Proton
  prefix:
  `~/.steam/steam/steamapps/compatdata/1086940/pfx/drive_c/users/steamuser/AppData/Local/Larian Studios/Baldur's Gate 3/`.
  If the game is in another Steam library folder, `steamapps/compatdata/1086940/` is under that library instead.
  Flatpak Steam keeps its files under `~/.var/app/com.valvesoftware.Steam/` *(unverified: the exact path below it)*.
- **Mods folder** for installing by hand: the `Mods` folder inside that user-data folder.
- **BG3 Mod Manager:** the steps above are the same *(unverified on Linux)*.

## Where to find it in the game
- The advisor window opens by itself in character creation, the Withers respec and every level-up of your own
  character; **F7** (pressed alone) toggles it. In multiplayer each player needs the mod.
- For a character with a class from another mod that no build uses it stays closed and marks nothing. **F7** still opens
  it, and you can pick a build by hand.
- Choices the build wants are starred (`*`) in the game menus; tiles and spell icons get a rainbow outline.

## Uninstall
Disable or remove Build Advisor in the mod manager (or delete the pak from the Mods folder). Nothing is written to
your saves.
