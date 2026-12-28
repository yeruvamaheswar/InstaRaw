<p align="center"><img src="assets/logo.png" width="160" alt="InstaRaw logo: a camera aperture with a lightning bolt"></p>

# InstaRaw

A fast, free photo viewer for Mac, for RAW and every other photo format. Use it before you edit: look through a shoot, keep the good photos, delete the bad ones.

- **Fast.** On an M1 Pro with 24-megapixel Sony files, the next photo shows in about 2 ms.
- **Every format.** RAW, JPEG, HEIC, PNG, TIFF, WebP, AVIF, JPEG XL and anything else macOS can read. A GIF shows its first frame.
- **Safe.** It never edits a photo. Stars go in a separate file. Delete moves it to the Trash, and ⌘Z brings it back.
- **Private.** It never uses the network.

## Install

1. Download `InstaRaw.zip` from the [latest release](https://github.com/yeruvamaheswar/InstaRaw/releases/latest) and unzip it.
2. Move `InstaRaw.app` to Applications and open it.
3. macOS will say it cannot check the app, because it is not notarized by Apple. Go to System Settings, Privacy & Security, and choose **Open Anyway**. You do this once.

To open photos with a double-click in Finder, choose **InstaRaw > Open Photos with InstaRaw by Default…**. macOS asks you to approve each type. **Stop Opening Photos by Default…** undoes it.

Needs macOS 14 or later. You can also [build it yourself](#build).

## Learn it as you go

You do not have to know any key. The actions for a photo are buttons on the right, each with its key printed on it.

- **Folders on the left:** cards and disks, recent folders, and the folders on this Mac. Click one to see its photos.
- **Tools on the right:** keep, stars, zoom, compare and the rest, with counts for the shoot and the camera settings of the photo.
- **Hide what you do not need:** three buttons at the top right of the window hide the folders, the thumbnails below, or the tools. The keys are **L**, **T** and **R**, and **Tab** hides or shows all three.
- **?** shows every key on one sheet.
- After you click a button, InstaRaw names the key for next time. It stops once you have used that key three times.
- A short tour starts the first time you open a folder. **Help > Show the Tour** starts it again.

## Keys

| Key | Action |
|---|---|
| ? | Show all keys |
| L, T, R, Tab | Hide or show the folders, the thumbnails, the tools, or all three |
| ⌘O, or drop a folder | Open a folder, camera card or photos |
| ← → | Previous, next |
| Home, End | First, last |
| Pinch | Zoom in and out around the pointer, up to 800%. Scroll with two fingers, or drag, to pan |
| Space, Z, click, or double-tap with two fingers | Zoom to 100% and back |
| C | Compare side by side: 2, 3, then 4 photos. They zoom and pan together. ← → or a click picks one, Esc ends it |
| B | Group bursts: shots taken within a second of each other become one thumbnail and one step. ↑ ↓ look inside. Marks, stars and Delete still act on one photo |
| F | Show what is sharp, in green |
| E | Show what is blown out, in red, and what is black, in blue |
| P, X, U | Keep, reject, clear mark |
| 1 to 5, 0 | Give a RAW file stars, or clear them |
| Delete | Move this photo to the Trash |
| ⌘⌫ | Move all rejects to the Trash, after you confirm |
| ⌘Z | Undo the last move to the Trash |
| ⌘E | Copy keepers to a folder. Never replaces a file |

A photo deleted from a camera card stays on the card, in its Trash, until you empty the Trash. Undo works until you quit; after that, use Put Back in the Trash.

## Stars and Lightroom

Stars are saved in a small `.xmp` file beside the RAW file, where Lightroom, Bridge and Capture One look for them. Lightroom reads it when you import the photo. For a photo already in Lightroom, choose Metadata > Read Metadata from File there. That also replaces its edits in the Lightroom catalog with those in the `.xmp` file, so save them first with Metadata > Save Metadata to File, before you give stars here.

If the `.xmp` file is already there, only its rating changes and your edits stay as they are. Copy Keepers copies the `.xmp` file too. Moving a photo to the Trash leaves it where it was. JPEG, HEIC and DNG files keep their rating inside the photo, which InstaRaw never changes, so they cannot have stars here.

## What it lists

A folder opens with its subfolders. One photo opens at once, and the photos beside it follow. Several photos open as they are. A RAW file and a JPEG of the same shot are two photos, and deleting one leaves the other.

The app stays ready after you close its window, so the next photo opens faster. Quit with ⌘Q.

## Cameras

It opens every RAW format that macOS supports. Sony ARW files take the fastest path. It has been tested only with Sony A7 III files, so reports about other cameras are welcome.

## How it is fast

A RAW file contains a JPEG preview. InstaRaw reads it directly from Sony files (about 8 ms), then swaps in the real RAW render (about 300 ms). Both are prepared for the next photos before you reach them, at screen size and at 100%.

Other photos are decoded on the graphics chip. On the same Mac, from asking macOS to open a 24-megapixel photo until it is on screen:

| | InstaRaw | Preview |
|---|---|---|
| JPEG, app already running | 0.15 s | 0.43 s |
| JPEG, app closed | 0.59 s | 0.93 s |
| HEIC, app already running | 0.16 s | 0.93 s |
| HEIC, app closed | 0.49 s | 1.33 s |

Medians of 3 tries on macOS 27. Large PNG and compressed TIFF files take 0.3 to 0.6 s to decode in any case.

The app uses 1 to 2 GB of memory with 24-megapixel photos, and more with larger ones. It gives most of it back when you close the window.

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

Marks are saved in `~/Library/Application Support/InstaRaw/marks.json`. The list of recent folders stays in the app's settings on this Mac. Right-click a folder to remove it from the list.

## License

[MIT](LICENSE)
