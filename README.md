<p align="center"><img src="assets/logo.png" width="160" alt="InstaRaw logo: a camera aperture with a lightning bolt"></p>

# InstaRaw

A fast, free RAW photo viewer for Mac. Use it before you edit: look through a shoot, keep the good photos, delete the bad ones.

- **Fast.** On an M1 Pro with 24-megapixel Sony files, the next photo shows in about 2 ms.
- **Safe.** It never edits a photo. Delete moves it to the Trash, and ⌘Z brings it back.
- **Private.** It never uses the network.

## Install

1. Download `InstaRaw.zip` from the [latest release](https://github.com/yeruvamaheswar/InstaRaw/releases/latest) and unzip it.
2. Move `InstaRaw.app` to Applications and open it.
3. macOS will say it cannot check the app, because it is not notarized by Apple. Go to System Settings, Privacy & Security, and choose **Open Anyway**. You do this once.

Needs macOS 14 or later. You can also [build it yourself](#build).

## Keys

| Key | Action |
|---|---|
| ⌘O, or drop a folder | Open a folder, camera card or RAW photo |
| ← → | Previous, next |
| Home, End | First, last |
| Space, Z or click | Zoom to 100%. Drag or scroll to pan |
| P, X, U | Keep, reject, clear mark |
| Delete | Move this photo to the Trash |
| ⌘⌫ | Move all rejects to the Trash, after you confirm |
| ⌘Z | Undo the last move to the Trash |
| ⌘E | Copy keepers to a folder. Never replaces a file |

A photo deleted from a camera card stays on the card, in its Trash, until you empty the Trash. Undo works until you quit; after that, use Put Back in the Trash.

## Cameras

It opens every RAW format that macOS supports. Sony ARW files take the fastest path. It has been tested only with Sony A7 III files, so reports about other cameras are welcome.

## How it is fast

A RAW file contains a JPEG preview. InstaRaw reads it directly from Sony files (about 8 ms), then swaps in the real RAW render (about 300 ms). Both are prepared for the next photos before you reach them, at screen size and at 100%. This uses about 700 MB of memory with 24-megapixel photos, and more with larger ones.

## Build

Needs Xcode.

```sh
./build.sh          # makes dist/InstaRaw.app and dist/InstaRaw.zip
swift test
INSTARAW_PHOTOS=/path/to/folder swift test   # also decodes your own photos
```

## Log and saved marks

See what the app does and how long each photo took:

```sh
log stream --predicate 'subsystem=="io.github.yeruvamaheswar.instaraw"'
```

Marks are saved in `~/Library/Application Support/InstaRaw/marks.json`.

## License

[MIT](LICENSE)
