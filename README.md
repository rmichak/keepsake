# Keepsake

A Mac app that gathers photos scattered across folders and cloud drives into one library,
keeps each photo once, and makes them findable by who is in them, where they were taken,
what they show and when.

Everything runs on the Mac. No photo is uploaded anywhere.

## Screenshots

*The sample photos are AI-generated and the family in them is fictional.*

**One library, newest first.** Photos from every folder and cloud drive, each kept once.

![The photo library grouped by month](docs/screenshots/photos.jpg)

**Who, where and what in every photo.** Faces are named in place; the panel shows when and
where it was taken, who is in it and what it shows.

![A photo open with named faces and its details](docs/screenshots/viewer.jpg)

**Recognition that follows children as they grow.** Emma is recognized from age 8 to 23.

![A person's page with faces from 2009 to 2025](docs/screenshots/person-emma.jpg)

**Search in plain words.** The bar under the search field shows how the request was read.

![Search results for Emma, Liam and Chloe together at the beach](docs/screenshots/search-beach.jpg)

**Name a group once.** Unknown faces are grouped by who they look like, ready to be named.

![People, with an unnamed group under Who is this?](docs/screenshots/people.jpg)

**Places, worked out offline** from each photo's location.

![Places list and map](docs/screenshots/places.jpg)

## Build and install

```bash
scripts/setup-models.sh        # one time: downloads the face models and converts them to Core ML (~5 min)
scripts/build-app.sh Release   # builds build/DerivedData/Build/Products/Release/Keepsake.app
```

Needs Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and
[uv](https://github.com/astral-sh/uv) (`brew install uv`, only for the model conversion).

## How it keeps photos safe

- **Source folders are read-only to Keepsake.** It lists files and reads them. It never
  moves, renames, edits or deletes anything in a folder you add.
- **Every import is verified.** Each file is fingerprinted (SHA-256), copied into the
  library, and the copy is read back and compared before it counts as imported.
- **Folders shows the accounting.** For each folder: how many files are safely in the
  library, how many are waiting, and how many are a problem. A folder is only marked safe
  when every photo and video in it has a verified copy. "Save a Report of Every File"
  writes a CSV with the fate of each file.
- **Online-only placeholders are called out.** Older Dropbox "Smart Sync" leaves zero-byte
  files whose content lives only in the cloud. Keepsake counts these as *not on this Mac*
  and will not call the folder safe.
- **Nothing is ever deleted.** Hiding a look-alike only removes it from browsing.
- **Health → Check Every File** re-reads the whole library against its fingerprints.

On the same APFS disk, library copies are clones: they share storage with the original, so
importing photos that are already on the Mac takes almost no extra space.

## Where photos can come from

- **Folders**, including cloud folders (OneDrive, Google Drive, Dropbox). Online-only files
  are downloaded when imported and then handed back to the cloud app, so importing does not
  fill the disk twice. The cloud app has to be running and signed in.
  If a folder moves (a cloud app changes where it keeps its files, as Dropbox does when it
  moves into `~/Library/CloudStorage`), choose **This Folder Has Moved…** from the folder's
  ⋯ menu, or run `keepsake-cli move-source <current folder> <new folder>`. Keepsake then
  looks in the new place: what was already imported stays accounted for and is not read
  again, and files that were empty placeholders before are picked up. It first checks that
  the photos it knows are there, so a cloud folder that is still filling in is not used by
  mistake. Nothing on disk is moved or changed.
- **Apple Photos**, including iCloud Photos. With "Optimize Mac Storage" on, the Photos
  library folder holds only previews, so Keepsake asks the Photos app for each original
  (macOS asks your permission once). Nothing in Photos is changed.

## The library folder

```
Keepsake Library/
  Originals/2015/07/IMG_1234.jpg   the photos, by year and month taken
  Database/keepsake.sqlite         the catalog
  Thumbnails/  Faces/              previews (can be rebuilt)
```

The library refers only to itself, so it can be moved to another drive: quit Keepsake, move
the folder, then open it from Settings → Library.

## Keeping the originals in a cloud drive

The photos themselves don't have to fit on the Mac. In Settings → Library, choose "Keep
Originals in a Cloud Drive or Another Folder" and pick a folder in Google Drive, iCloud
Drive, OneDrive, or on another disk. The catalog, thumbnails and face data stay in the
library, so browsing and search stay instant.

What happens to each photo:

1. It is imported into the library folder and analysed, as usual.
2. It is copied to the other place, the copy is read back and compared with the fingerprint
   taken at import, and only then is the library's copy removed.
3. In a cloud drive, once macOS reports the file fully uploaded, this Mac's copy is handed
   back and the file becomes online-only. It downloads again when opened.

"Use at most … GB" caps how much of the other place Keepsake uses. Cloud storage is often
shared with other things (a full Google account stops Gmail); anything over the cap stays on
the Mac. From the command line: `keepsake-cli originals <folder> --limit-gb 45`.

## People

1. Keepsake finds every face and groups faces that look like the same person.
2. In **People → Who is this?**, name a group. Every face in it becomes an example.
3. From then on that person is recognized automatically. Confident matches are named
   outright; less certain ones wait in the person's **To Confirm** tab for a yes or no.
   A face crop alone is often not enough to tell, so pointing at a face there (or in **All
   Faces**) shows the whole photo it came from beside the grid, with that face outlined and
   the date, place and other named people listed. Clicking the face opens the photo large,
   with the yes and no buttons in place and the arrow keys moving to the next face.
4. Every answer is remembered, including "no", so the same mistake is not repeated.

**Fixing wrong names.** On a person's **All Faces** (or **To Confirm**) tab, click **Select
Faces…**, pick the faces that aren't them (one by one, **Pick All 2011** on a year's heading, or
**Pick → Everything Before → 2025**), then choose **These Aren't …** to take the name off, or
**It's Someone Else** to give them the right name (including someone new). The banner that
follows has **Undo**. Right-clicking a face offers the same for that face. If a birthday is set,
faces from before it are flagged with a button to pick them all. In a photo, the **⋯** beside
each name under **Who** does the same for that one face.

**Children growing up.** An example counts for less the further its photo's date is from the
photo being judged, and much more steeply during childhood. A six-year-old is matched
against examples from around age six, not against the adult. As confirmed faces accumulate
year by year, recognition follows the person from toddler to adult, and a younger sibling is
not mistaken for an older one at the same age. Setting a birthday sharpens this and enables
searches like "Emma age 5".

## When a photo was taken

A photo's date only ever comes from the photo itself or from you:

- the camera's or phone's own record in the file (or a video's), or the photo service's record
  (Apple Photos, a Google Takeout export);
- a date printed on the picture: the orange "'98 7 15" a film camera stamps in the corner, or a
  date a digital camera burned in. Stamps are read digit by digit from their seven segments,
  even when the photo is sideways or upside down. Dates written inside screenshots, documents,
  graphics and posts are ignored (a picture with more than a couple of lines of text is not a
  stamped photo), and so is a row of what look like nothing but 1s, which is almost always thin
  red streaks in the scene. `keepsake-cli read-date <files>` shows what the reader sees;
- a date you set or accept.

A file name ("2023-04-07 09.46.53.jpg"), a folder name ("Disney 2012") or the file's own
timestamp is only a **suggestion**. Those dates are often when a file was copied, downloaded or
scanned, so the photo's date stays **unknown** until you accept it. **Dates to Check** in the
sidebar lists every photo whose date is unknown, grouped by what is suggested: **Use These
Dates** accepts a whole month at once, **Set One Date for All…** dates a batch of scans you
know, and selecting photos acts on just those. Each change can be undone. The same screen lists
dates read from printed stamps, to look over, and photos that only record when the file was
last saved. A photo's info panel offers the same choices. Files are never changed.

Photos already in the library are looked over once in the background for a printed date (their
originals are fetched from the cloud drive for this and handed straight back).

## Search

Type in plain words; the bar under the search field shows how it was understood.

| Type | Finds |
| --- | --- |
| `Emma at Disney World` | photos with Emma taken at any Disney World park, or from a folder named for it |
| `Liam, Emma and Chloe together at the beach` | photos with all three, showing a beach |
| `Emma age 5` | photos from the year she was five (needs her birthday) |
| `Christmas 2015 to 2018` | Christmas scenes across those years |
| `Liam alone`, `videos of Liam`, `summer 2019 pool` | what they say |

Place words match towns, states, countries, built-in landmarks, places you named yourself,
and the names of the folders a photo came from.

## Command line

`keepsake-cli` drives the same engine without the app:

```bash
swift build -c release
.build/release/keepsake-cli --library ~/Pictures/"Keepsake Library" add ~/Pictures/Scans
.build/release/keepsake-cli --library ~/Pictures/"Keepsake Library" run      # scan, import, analyze
.build/release/keepsake-cli --library ~/Pictures/"Keepsake Library" status
.build/release/keepsake-cli --library ~/Pictures/"Keepsake Library" search "sunset in Hawaii"
```

## Testing the app by script

`scripts/ui.applescript` drives the real window through accessibility (press a control,
choose from a menu, type into search, answer a file panel); the controls carry identifiers
for it. `scripts/shot.sh <screen> <png>` relaunches the Debug build on one screen and
captures its window. Both need a library to point at: set one with
`defaults write com.michak.Keepsake libraryPath <folder>`, and use a throwaway one.

To test without disturbing a running Keepsake, `scripts/make-test-app.sh <Keepsake.app> <folder>`
makes a copy named KeepsakeTest with its own settings (`com.michak.KeepsakeTest`); run the
scripts with `KEEPSAKE_PROCESS=KeepsakeTest` to drive that copy. Pop-up menus cannot be opened
through accessibility on current macOS; `ui.applescript menuitems` shows what one offers when
it can, and `scripts/click.swift` makes a real click where that is needed.

## Layout of the code

```
Sources/KeepsakeCore/   the engine (import, metadata, places, faces, search, pipeline)
Sources/keepsake-cli/   command-line driver
App/                    the SwiftUI app (XcodeGen project)
Tests/                  swift test
scripts/                model setup, app build, icon, gazetteer
```

## Credits and licenses

Keepsake's own code is under the MIT License (see `LICENSE`).

- Face models: InsightFace `buffalo_l` (SCRFD detector, ArcFace R50). They are not part of
  this repository: `scripts/setup-models.sh` downloads them from InsightFace. The pretrained
  models are licensed for non-commercial use only.
- Place names: GeoNames, CC BY 4.0.
- Database: GRDB.swift, MIT.
