# No One Lives Forever — native macOS port

A native Apple Silicon port of *The Operative: No One Lives Forever*
(Game of the Year Edition). The game's own code runs on a LithTech 2 engine
layer written for macOS: no emulation, no Wine, no virtual machine.

![The splash screen](screenshots/splash.png)

![Marrakech, M01S02: "Meet Bruno in the main lobby"](screenshots/marrakech.png)

## What it is

- **The original game code**, compiled for arm64 macOS: the client shell
  (interface, weapons, HUD, cinematics) and the object DLL (AI, triggers,
  doors, the mission logic).
- **A new engine** behind LithTech 2's own interface (the SDK headers):
  world, rendering, collision and physics, models and animation, sound and
  music, input, save games. The GPL Jupiter EX source (NOLF 2's engine) was
  used as a reference.
- **As close to the original as possible.** The few changes to the game's own
  sources are listed one by one in [DEVIATIONS.md](DEVIATIONS.md).

## Features

- Metal renderer (software renderer as fallback), widescreen resolutions,
  display-synced 60 fps
- CoreAudio sound; the music through the port's own DirectMusic replacement
  (DLS synth and style playback), and the Mac release's recorded music as it is
- The game's menus, missions, saves and quick save/load, custom key bindings
- A SwiftUI launcher (`NOLF1.app`) that finds the game data, or imports it from
  the game discs, and starts the game

## Requirements

- A Mac with Apple Silicon and Xcode, to build
- **Your own copy of No One Lives Forever, Game of the Year Edition** — the
  installed game folder, the two Windows discs, or the Mac disc (or images of
  them). The game data is not part of this project.

## Building and playing

Open `NOLF1.xcodeproj` and build the `NOLF1 Launcher` scheme (it builds and
embeds `nolf1`, the engine and client, and `libnolfobject.dylib`, the game's
object DLL). Run `NOLF1.app`, tell it where the game is, and press **Play**:

- **Choose…** uses an installed game folder (or a folder with both copied
  Windows discs) where it is.
- **Import disc…** copies the game off its discs, which are not needed
  afterwards. It takes a disc in the drive, a folder, or a disc image, and
  recognises the game by its files. The Windows edition is two discs: choose
  both at once, or one after the other.

Any image macOS can open will do; ISO is the safe choice, and formats such as
DAA have to be converted first. The Mac disc is an exception: macOS no longer
reads its file system, so the disc itself does not show up, but the importer
reads an *image* of it, and unpacks the game from the installer on it.

An import takes 1 to 1.1 GB in `~/Library/Application Support/NOLF1/Game Data`.
On the command line: `NOLF1.app/Contents/MacOS/NOLF1 --import <folder> <disc or image>...`

Settings are kept in `~/Library/Application Support/NOLF1`, logs in
`~/Library/Logs/NOLF1`.

## Legal

No One Lives Forever, The Operative and their associated logos are trademarks
of Twentieth Century Fox Film Corporation. LithTech is a trademark of
LithTech, Inc. This project contains no game data; you need a legally owned
copy of the game to play.
