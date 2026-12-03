# Floppify

A native macOS app for USB floppy drives. Dump floppies to `.img` files, write images back to disk with verification, and keep FAT12 volumes clean of macOS metadata.

> **Status:** early development. Not usable with real hardware yet.

## Features

- Detects USB floppy drives and the inserted media (720K and 1.44M)
- Reads a disk to a raw `.img` with retries; unreadable sectors are zero-filled and reported
- Writes an `.img` to disk via drag & drop, then verifies every sector
- Live sector map and progress for every disk operation
- FAT12 inspector: volume label, OEM name, boot sector, file tree, bad clusters
- Quick erase with DOS-style bad cluster marking, new blank images, volume label editing
- Removes macOS junk (`.DS_Store`, `._*`, `.Trashes`, `.fseventsd`, `.Spotlight-V100`, ...) on eject or on demand, for disks and images
- Batch dumping for archiving stacks of disks, disk-to-disk copy with a single drive, surface scan, verify against an image
- Imports `.zip`, `.img.gz`, `.ima`, `.vfd`, `.IMD` and `.TD0` images

## Safety

Floppify writes to raw devices, so it is built to refuse anything that is not a floppy in a USB floppy drive: internal disks, the boot disk, external drives, USB sticks and mounted disk images are rejected by a guard with unit-tested rules. The device is checked again right before it is opened and its size is verified after opening. Raw access goes through the system `authopen` prompt; there is no privileged helper.

## Requirements

- macOS 12 Monterey or later, Apple silicon or Intel
- A USB floppy drive (UFI). Tested with TEAC.
- 720K (DD) and 1.44M (HD) PC-formatted disks

Not supported: 1.2M and 360K, DMF, Amiga, Atari and Mac GCR formats, low-level formatting. These need flux-level hardware such as Greaseweazle.

## Building

    brew install xcodegen
    xcodegen generate
    open Floppify.xcodeproj

Core logic lives in `Packages/FloppifyCore` and is tested on macOS and Linux:

    cd Packages/FloppifyCore && swift test

## License

MIT
