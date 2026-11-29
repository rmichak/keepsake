# Keepsake design

Date: 2026-11-25. Decisions and the reasons for them. The README covers how to use and build it.

## Goal

One library for a family's photos, gathered from folders and cloud drives without ever
putting the originals at risk; findable by person, place, content and date; with face
recognition that follows children as they grow.

## Decisions

**Copy into a managed library; never touch sources.** The alternative, indexing photos
where they sit, leaves no single location and breaks when a cloud folder changes. Copies on
the same APFS volume are clones, so the cost is near zero for photos already on the Mac.

**Identity is the SHA-256 of the file.** The same bytes in three folders are one asset with
three recorded origins. Each source file has a status (pending, imported, duplicate, error,
missing, unavailable), which is what makes "is this folder fully accounted for" answerable.

**Zero-byte media files are a status, not noise.** Older Dropbox "Smart Sync" folders can
be almost entirely online-only placeholders. Skipping them would have let the app
report the folder as safe. They are recorded as `unavailable` and block the safe verdict.

**Core ML, not ONNX Runtime.** The official ONNX Runtime repositories returned 404 during
development and only week-old look-alike forks were available, so the InsightFace models
are converted to Core ML at setup time (`scripts/convert_models.py`) and verified against
the PyTorch reference. This also removes a binary dependency.

**SCRFD keypoints for alignment.** ArcFace is sensitive to how the face is cropped. Using the
detector it was trained with gives the alignment it expects.

**People are galleries of dated examples, not one average face.** A person is scored by the
three closest examples after a penalty for the time between photos, steep in childhood. This
is what lets a child at six and the same person at twenty be one identity without merging
siblings. Verified on real photos: a person named only from 2019 pictures was recognized
automatically in 2011 pictures taken as a child.

**Suggest more than assign.** Automatic naming needs a high score and a clear lead over the
runner-up. Everything else is a suggestion the user confirms, and rejections are stored.

**Very poor faces are not grouped.** Fingerprints of blurry or tiny crops resemble each
other and form one large junk pile. Faces under a quality floor stay out of groups but can
still be named by hand or matched to someone already named.

**Places work offline by default.** GeoNames gives town, county, state and country; a
built-in list covers major landmarks; folder names are indexed. Apple Maps lookups for
point-of-interest names are opt-in because they send photo coordinates off the Mac.

**Search is a small grammar, not a language model.** It extracts known names, dates, and a
dictionary of everyday concepts, then queries SQLite FTS5. It is instant, private and shows
the user how the query was read.

**Independent background lanes, state in the database.** Scanning, importing, analysis and
storage each run on their own thread. The first read of a cloud or protected folder makes
macOS ask the user's permission and blocks until answered, and cloud downloads can crawl;
neither may hold up the rest. Progress lives in table columns, so quitting at any point
loses nothing, and a lock file keeps a second process off the same library.

**Originals can live elsewhere; the catalog cannot.** The disk on the development Mac could
not hold the collection, so originals may be kept in a cloud drive or on another disk while
the SQLite catalog, thumbnails and face crops stay local (a synced folder is no place for a
live database). New photos always land in the library folder first and move only after
analysis, so importing and analysis never depend on the other place. A move removes the old
copy only after the new one has been read back and matched to the import fingerprint; until
then the old copy is the one served. In a cloud drive, the local copy is released only when
macOS reports the upload complete, and the drive itself refuses to release anything it has
not fully stored. A user-set cap limits how much cloud space is used.

**Apple Photos is read through PhotoKit.** With iCloud Photos optimizing storage, the
library package holds previews, not originals; scanning it as a folder would find two files
and call it done. Photos is asked for each original instead.

## Not done yet

Albums and saved searches; batch date correction for scans; text recognition in photos; semantic
("a kid on a swing") search; writing names and places back to XMP sidecars; a guided
"remove originals" step for folders that are fully accounted for.
