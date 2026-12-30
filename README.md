# DiskMap

A small native macOS app that shows what is using your disk space, as an interactive ring chart.

Written in Swift and SwiftUI, with no dependencies.

## Features

- Ring chart five levels deep, with a matching list sorted by size
- Scans the startup disk, external disks or any folder
- Shows hidden space (snapshots, protected files) and macOS itself as separate slices
- Show in Finder, or move to the Trash after confirmation
- Never downloads iCloud files just to measure them
- Command-line mode

## Requirements

- A Mac with Apple Silicon, macOS 14 or later
- Xcode, or the Command Line Tools (`xcode-select --install`)

## Build

```bash
git clone https://github.com/jiceher/DiskMap.git
cd DiskMap
bash build.sh
```

This creates `build/DiskMap.app`. To install and open it:

```bash
cp -R build/DiskMap.app /Applications/
open /Applications/DiskMap.app
```

### Full Disk Access (recommended)

Without it, protected folders are counted as hidden space, and macOS may ask for permission several times.

1. Open **System Settings > Privacy & Security > Full Disk Access**.
2. Add `DiskMap.app` and switch it on.
3. Quit and reopen DiskMap.

The app is signed locally, without an Apple developer certificate, so you may need to grant access again after each rebuild.

## Use

Choose a disk and click **Scan**, or click **Choose a Folder…**

| Action | Result |
|---|---|
| Click a slice or a list row | Open that folder |
| Click the center, or press Cmd-Up | Go up one level |
| Click a name at the top | Jump to that folder |
| Hover over a slice | Show its path and size at the bottom |
| Right-click | Show in Finder, or Move to Trash |

Space is only freed once you empty the Trash.

Move to Trash is not offered for system files, for standard folders such as Documents or Library, or for items directly inside Library. Everything else is up to you, so check before you delete.

### Command line

```bash
build/DiskMap.app/Contents/MacOS/DiskMap --scan ~/Documents 2
```

The last number is how many levels to show (2 by default). Each level lists the 12 largest items.

## How sizes are measured

- Sizes are the space taken on disk, not the length of the files. Files with several hard links are counted once.
- Items under 1 MB are grouped as "small items".
- APFS clones (copies that share storage) are counted in full each time, so deleting one may free less than shown.
- Other disks mounted inside the scanned folder are skipped.

## License

[MIT](LICENSE)
