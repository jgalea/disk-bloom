<div align="center">

# Disk Bloom

[![Download](https://img.shields.io/badge/DOWNLOAD-v1.2.0-0A84FF?style=for-the-badge)](https://github.com/jgalea/disk-bloom/releases/latest)
[![License](https://img.shields.io/badge/LICENSE-MIT-5C9E31?style=for-the-badge)](LICENSE)
[![Built by](https://img.shields.io/badge/BUILT%20BY-JEAN%20GALEA-8A2BE2?style=for-the-badge)](https://jeangalea.com)

**A free, native macOS disk space visualizer that tells you what a folder is, not just how big it is.**

</div>

macOS disk space visualizer, a free alternative to DaisyDisk, GrandPerspective, Disk Inventory X, OmniDiskSweeper, and cross-platform tools like SquirrelDisk, WinDirStat and WizTree.

Pick a volume or folder, get a fast concurrent scan, then explore an interactive sunburst: hover for size/percent, click a segment to zoom in, click the center to go back up, right-click to reveal in Finder or move to Trash (never hard-deletes).

![Disk Bloom scanning a folder](assets/screenshot.png)

The scanner counts what's actually on disk: hardlinked files count once (du semantics), firmlinked directories aren't double-counted, symlinks are never followed, and scans stay on one volume. A whole-disk total matches `df`.

## Reclaim

![The Reclaim panel](assets/reclaim.png)

A size chart can tell you a folder is 74 GB. It can't tell you what that folder is or what to do about it, and for tool-owned directories "select and trash" is usually the wrong answer. The Reclaim panel (⇧⌘R) adds three things the chart can't show on its own:

Known owners. Xcode DerivedData, simulator runtimes, npm and Homebrew caches, `node_modules`, Docker and OrbStack disk images, and others are recognized by path. Each one says what owns it, whether it regenerates by itself or needs checking first, and the correct reclaim step. For a Docker or OrbStack image that step is a command, since the space is inside the image and deleting the file destroys the tool. Folders owned by the same tool are added up, so forty scattered `node_modules` show as one finding with their total and the largest places.

Cold data. Every node carries its modification time, and a directory reports the newest one in its subtree, so a folder counts as untouched only when nothing inside it has been. Large things nothing has opened in months are listed separately from large things in daily use.

Held space. Local Time Machine snapshots pin the blocks of deleted files, so free space often doesn't move by as much as you just deleted. The panel says how many snapshots are holding blocks and how much is purgeable. On a whole-disk scan it also says how much of the listed total is cloned copies sharing the same blocks.

## Command line

`bloom-report` prints the same findings as text. It only reads.

```
cd Packages/BloomCore
swift build -c release --product bloom-report
.build/release/bloom-report ~/Projects
```

`--save <file>` keeps the scan so later runs can read it instead of scanning again, and `--top <n>` sets how many folders to list.

## Exclusions

Settings takes a list of folders the scanner never descends into. An excluded tree is never opened, costs nothing to skip, and contributes nothing to any parent's total. Useful for an rsync `--link-dest` mirror or any folder whose size you've already decided about.

## Install

Download the latest release, unzip it, and drag Disk Bloom to Applications. It's signed with a Developer ID certificate and notarized by Apple, so it opens on a double-click with no warning and no right-click-open dance.

Requires macOS 14 or later.

## Build

```
xcodegen
xcodebuild -project Bloom.xcodeproj -scheme Bloom -configuration Release build
```

Engine tests: `cd Packages/BloomCore && swift test`

## Privileged scanning

- "Scan as administrator" (welcome screen or Settings) runs the embedded `bloom-scan` helper with admin privileges, one password prompt per scan. The helper scans with the same engine and hands the tree back via a serialized temp file.
- For everyday scans, grant the app Full Disk Access (System Settings → Privacy & Security). The welcome screen offers this when not granted. That's what stops macOS's per-folder permission pop-ups.

## Debug flags

- `--autoscan <dir>`: skip the welcome screen and scan a path
- `--autofocus <child>` / `--autotrash <child>`: drive zoom/trash for screenshot testing
- `--report <path>`: write the scanned tree as text and exit
- `--snapshot <dir> --out <png>`: render a chart offscreen to PNG
- `--uishot <png>`: capture the app window to PNG
- `--autoinsights`: open the Reclaim panel after a scan, for screenshot testing
- `--panelshot <png> --autoscan <dir>`: render the Reclaim panel offscreen to PNG
- `--icon <png>`: render the app icon artwork
