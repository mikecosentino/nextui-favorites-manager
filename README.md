# Favorites Manager.pak

Quickly launch, and edit, your favorite games and apps.

Built to sit at the top of the home screen via a shortcut (one it can
create itself) (`Create Favorites Shortcut`, below), or via the **Shortcuts**
pak -- so Favorites is one press away from boot.

## Install

Copy the whole `Favorites Manager.pak` folder to:

```
/mnt/SDCARD/Tools/<platform>/Favorites Manager.pak
```

`<platform>` is `tg5040` (Trimui Brick / Smart Pro) or `tg5050`. Binaries for
both ship in `bin/`.

## Using it

**Favorites screen** — the list you land on. Grouped under an unselectable
system header per console, sorted by system then by game. 

If any Tools/`<platform>`/\*.pak is favorited (see Edit mode, below), a
`Tools` header and its favorited tools appear after the last console.

Below everything — games and tools alike — sit two pinned rows:
`Edit Favorites` and `Create Favorites Shortcut`.

| Button | Action |
| --- | --- |
| **A** | Play, or Resume when NextUI has a save state for that game (the row itself says which) |
| **X** | Unfavorite the highlighted row, without leaving the list |
| **SELECT** | Filter |
| **B** | Exit |

A's label swaps to "Resume" per row, same as it would on NextUI's own home
screen; the button itself always does whichever the label says, so there is
no separate resume button here the way there used to be.

**Edit mode** — every Roms folder that has games in it, plus a `Tools` row
after the last console listing every Tools/`<platform>`/\*.pak — a pak is
favorited the same way a game is. 

| Button | Action |
| --- | --- |
| **A** | Open a folder, or heart / unheart the highlighted game or tool pak |
| **X** | Done — back to the favorites list from any depth |
| **B** | Up one level |

**Create Favorites Shortcut**, pinned below `Edit Favorites` on the
favorites screen, writes `0) Favorites (SHORTCUT)` into /Roms/ — the same
marker, `.m3u`, and `target` files NextUI's own Shortcuts.pak writes for a
tool shortcut — so this pak can pin itself to the top of the home screen
without Shortcuts.pak needing to be installed to create it. 

A favorited game shows the badge from `resources/favorite.png` on the right of its
row, and a Roms folder shows the same badge when it holds at least one
favorite. Toggles are written through immediately; there is no save step.

## The favorites file

A plain NextUI collection — one SD-card-relative path per line:

```
/Roms/SNES (SFC)/Super Metroid (USA).sfc
/Roms/Sony PlayStation (PS)/Final Fantasy VII/Final Fantasy VII.m3u
```

Where it lives, in order of preference:

1. An existing `*favorite*.txt` (or `*favourite*.txt`) already in
   `/mnt/SDCARD/Collections/Favorites.txt`.
   The pak adopts it, so the list is **shared** with NextUI's own Collections
   screen rather than duplicated.
2. A `favorites.txt` an older install left in
   `.userdata/<platform>/Favorites Manager/` — moved into Collections on first run.
3. Otherwise `/mnt/SDCARD/Collections/Favorites.txt`, created the first time you
   favorite something. Nothing is written before that: an empty `.txt` in
   Collections shows up on the home screen as an empty collection.

Deleting the last favorite deletes the file, for the same reason.

The file is kept sorted by the name NextUI displays it under, so the pak's list
and the Collections screen read the same way.

## Behaviour worth knowing

- **Playing** resolves the emulator from the `(TAG)` in the Roms folder name,
  preferring `Emus/<platform>/<TAG>.pak` over the bundled one — the same order
  NextUI uses. It also appends to **Recently Played** and starts `gametimectl`,
  so a game played here is tracked like one started off the home screen. Quitting
  the game returns you to the favorites list.
- **Disc games** are recorded as the `.m3u` (multi-disc) or `.cue` (single disc)
  inside the game folder, never the folder. Hearting any single disc of a
  multi-disc game hearts the `.m3u`, matching how NextUI records recents.
  Launching an `.m3u` hands the emulator the first disc.
- **Display names** are a transcription of NextUI's `getDisplayName()`, so a row
  reads the same here as on the home screen — including `map.txt` aliases in a
  Roms folder, and `map.txt` entries that hide a file.


## Misc


Logs land in `$LOGS_PATH/Favorites Manager.txt` on each run.

## Layout

```
Favorites Manager.pak/
├── launch.sh
├── pak.json
├── bin/
│   ├── tg5040/{minui-list,minui-presenter}
│   └── tg5050/{minui-list,minui-presenter}
└── resources/
    └── favorite.png
```

`minui-list`, `minui-presenter`from [josegonzalez](https://github.com/josegonzalez).
