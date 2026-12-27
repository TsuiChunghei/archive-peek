# archive-peek

Two macOS tools that show file contents macOS itself refuses to show.

| App | What it does |
|---|---|
| **TrashPeek** | A standalone trash manager: browse, preview, restore and permanently delete anything in the Trash — without going through Finder's Quick Look at all. |
| **ArchivePeek** | A Quick Look extension: press **space** on a ZIP/TAR/GZ/BZ2/XZ in Finder and see inside it. |

Both share one parsing core (`Shared/ArchiveCore`) and one Xcode project.

## Why TrashPeek exists

On **macOS 27.3** Finder refuses to Quick Look items in the Trash (`Preview not
permitted`), even though `qlmanage -p` on the same file works and the file's permissions
are fine. Tinkering with SIP, TCC or `com.apple.macl` is not a fix and not worth the risk.

TrashPeek sidesteps the problem: it reads `~/.Trash` (and per-volume `.Trashes/<uid>`)
itself and renders previews with framework-level readers, so a broken system Quick Look
path cannot take the feature down.

## Layout

```text
archive-peek/
├── TrashPeek/                    # trash manager app (SwiftUI, non-sandboxed)
├── ArchivePeek/                  # host app (SwiftUI): drop-a-file harness + registration check
├── ArchivePeekExtension/         # Quick Look appex (AppKit): the actual Finder preview
├── Shared/ArchiveCore/           # archive parsing, plain SwiftPM package
├── Shared/TrashCore/             # trash scanning, put-back metadata, file operations
├── Scripts/generate-project.sh   # regenerates the .xcodeproj from project.yml
├── project.yml                   # XcodeGen spec — edit this, not the .xcodeproj
└── README.md
```

`ArchivePeek.xcodeproj` is **generated output**. Change `project.yml` and run
`Scripts/generate-project.sh`; editing the project file directly means losing changes on
the next regeneration.

Bundle IDs are `com.archivepeek.TrashPeek`, `com.archivepeek.ArchivePeek` and
`com.archivepeek.ArchivePeek.QuickLookExtension` — change them in `project.yml` if you
have a domain you'd rather use.

---

## TrashPeek

### The one hard requirement: Full Disk Access

macOS protects the Trash with TCC. Measured on this machine:

```
stat ~/.Trash/.DS_Store   → works
ls   ~/.Trash             → Operation not permitted
```

No sandbox setting changes that — **any** non-system program needs Full Disk Access to
list the Trash. TrashPeek is therefore deliberately **not sandboxed** (no entitlements
file at all). Grant access once:

**System Settings → Privacy & Security → Full Disk Access → enable TrashPeek**, then
quit and reopen the app. Until then the app shows a screen explaining exactly this,
instead of an empty list.

> Signing: TrashPeek is signed with a **stable local certificate**, not ad-hoc. With
> ad-hoc signing the app's designated requirement is literally `cdhash H"..."`, so every
> rebuild produces a brand-new identity and macOS discards the Full Disk Access grant.
> With a certificate the requirement becomes
> `identifier "com.archivepeek.TrashPeek" and certificate root = H"..."`, which survives
> rebuilds. Create the certificate once with `Scripts/setup-signing-cert.sh`; after that
> the grant sticks.

### What it does

- **The list is the main content**: it gets the window's title bar and toolbar, and
  the preview is a secondary pane beside it. It is deliberately **not** a
  `NavigationSplitView` sidebar — a sidebar takes the title and the toolbar with it, so
  the list ends up looking like an accessory and the empty preview pane holds the
  window's name.
- **Locations**: home trash plus every mounted volume's `.Trashes/<uid>`. There is no
  sidebar — the folders are a menu in the toolbar, and the menu only appears when there
  is more than one of them, because most machines have a single trash folder and a
  button that can only ever say "Home Trash" is noise.
- **The trash is shown as the folder structure it really is**: the top level of the
  trash folder, with every folder in it opened **in place** — the disclosure triangle
  in the name column reveals what is inside, indented, to any depth. This is the
  structure the Trash folder actually has on disk (a trashed folder keeps the tree
  inside it), **not** a hierarchy rebuilt from the put-back records: macOS files a
  deleted file flat into the trash root and remembers where it came from separately.
  The rules live in `TrashTree` in `TrashCore` and are unit-tested there. The
  "Folder" filter shows the same tree, limited to the folders in it.
- **A filter strip under the toolbar**: which *kind* of file is shown is a filter, not a
  place, so it gets a row of its own. Every kind carries its icon *and* its name, because
  the icons alone cannot tell a PDF page from a text page. "All" is the whole trash with
  its folder structure; a kind is a flat question ("every image"), so it answers with a
  flat list.
- **"Folder" is a tree, not a list**: the trash's folders are a structure, so the folder
  filter answers with one — the folders at the top of the trash, and under every opened
  folder the folders inside it, indented, to any depth. Only folders are in it: an
  application bundle is a directory on disk but it is its own kind, and a file is not a
  directory at all. The folders inside a folder are read when that folder is opened
  rather than by walking the whole trash up front, and what is inside a folder — files
  included — is one click away in the detail pane. The rule lives in
  `TrashTree.folderRows` in `TrashCore` and is unit-tested there.
- **Folder or kind, not both**: the two are two ways of looking at the trash. Picking a
  folder shows that folder; picking a kind shows that kind from *every* trash folder.
  Choosing a folder leaves the by-kind view behind.
- **The app opens on the structure**: the trash's own folders, as they sit on disk, with
  the ones inside them one click away. Icons and Columns are in the toolbar, but they are
  not what the window opens on — the structure is, because that is what a trash browser is
  for. The view mode is therefore not remembered between launches.
- **Previews that do not use Quick Look**:
  | Kind | Reader |
  |---|---|
  | Images | ImageIO, downsampled (a 60 MP photo is never rasterised at full size) |
  | PDF | PDFKit |
  | Video / audio | AVKit |
  | Text | UTF-8 head, capped at 512 KB |
  | Archives | `ArchiveCore` (zip / tar / gz / bz2 / xz / 7z) |
  | Folders | child listing plus measured size |
  | Applications | the bundle's own icon plus its `Info.plist` (identifier, version) |
  | Anything else | `QLPreviewView` — the only place Quick Look is used |
- **Restore**: one click when macOS recorded the original path, otherwise a folder
  chooser. An existing file is **never** overwritten — the name is made unique
  (`photo.jpg` → `photo 2.jpg`).
- **Delete**: single or multi-select, always behind a confirmation dialog that says the
  deletion is permanent. There is deliberately no "Empty Trash": every deletion starts
  from an explicit selection, so no stray click can wipe a whole trash folder.
- Search, and the type filter described above. Sorting works like
  Finder's list view: clickable column
  headers (Name / Extension / Size / Date Created / Date Modified / Date Deleted /
  Original Location) pinned above the list — click to sort, click again to reverse.
  Each date column has its own sort; created and modified read newest first like
  deleted. Extension sorts alphabetically by the suffix, so equal suffixes group
  together instead of being lumped under a broad kind. In icon view the same choice
  lives in the right-click "Sort By" menu.
- **Column widths and visibility**: every column can be resized by dragging the divider
  at its right edge, the way Finder's list view works — the space comes from the column
  on the right, and the last column grows into the free space at the edge of the
  window. A right-click on the header opens the menu that says which columns are shown
  (the same list is in the toolbar under "Columns"), and "Reset Columns" puts the
  defaults back. The widths and the visible set are remembered between launches. The
  rules live in `ColumnLayout` in `TrashCore` and are unit-tested there; the window
  fits the columns by shrinking them, so a narrow window never cuts the last one off.
- **Not every column is checked at first**: Name, Extension, Size, Date Modified and Date
  Deleted are shown, while Date Created and Original Location start unchecked — the
  creation date is the one column macOS often cannot answer, and the original location
  is already spelled out in the detail pane. Both are one click away in the header menu.
- **Check boxes, like Windows Explorer's "Item check boxes"**: every row has a box in
  front of its icon. It stays out of sight until the row is hovered (or is selected), so
  an untouched list looks exactly as before; ticking it adds the row to the selection
  **without clearing the rows already ticked**, which is what a plain click cannot do.
  Shift-click on a box ticks the whole run from the last box that was ticked. The box in
  the header ticks every row on screen, or clears them all; a dash means "some of them".
  The ticks *are* the selection — the preview pane, Delete and Command-click all read the
  same set — so the icon view and the column view's first column carry the same boxes.
  The rules live in `CheckedSelection` in `TrashCore` and are unit-tested there. The
  toolbar's **Check Boxes** button turns the column off and is remembered.
- **Row density**: **Compact / Standard / Relaxed** under the toolbar's **Density** menu
  decide how tight or loose the rows sit — the icon size, the room above and below each
  row and the text size in the list, and the thumbnail size and spacing in the icon view.
  The choice is remembered between launches.
- **Original Location**: the "where it came from" column, like Windows' Recycle Bin.
  macOS only records this for items trashed by Finder (a put-back record in the trash
  folder's `.DS_Store`); anything removed by `rm` or another tool shows `—`. The detail
  pane explains which case it is, and a "Reveal in Finder" button opens the recorded
  folder when it still exists.
- Icons are colour-coded: folders blue, main media kinds fixed colours, and every other
  suffix a stable colour derived from the suffix. Folders have no entry in the Extension
  column — they are told apart by the icon instead.
- **An application is not a folder**: a directory named `*.app` that carries a bundle is
  its own kind. It keeps the `app` suffix in the Extension column, it shows the bundle's
  own icon (read from `Contents/Resources`, not from the icon cache of the system), and
  the detail pane reads its `Info.plist` — identifier, version, minimum system. A plain
  folder that happens to be called `Backup.app` is still a folder: the suffix alone proves
  nothing, the bundle has to be there.
- **Multi-selection waterfall**: selecting several items replaces the detail pane with a
  staggered flow of small preview cards, so a batch of photos can be seen at once. Image
  tiles take 3 tracks, document tiles 4 (~1.35× wider, since text/PDF need more room);
  each tile is dropped on the lowest run of tracks, so tall portrait photos produce a
  genuine stagger. Tiles use cheap off-main snapshots (ImageIO thumbnail, PDF first page,
  text head, archive / folder names) rather than one heavy preview engine apiece;
  clicking a tile opens the full single-item preview. Capped at 24 tiles.

### Where the original path comes from

macOS has no public API for "put back". The original location lives only in the Trash
folder's `.DS_Store`, as two undocumented B-tree records per item: `ptbN` (original
name) and `ptbL` (original directory, stored in APFS firmlink form
`System/Volumes/Data/…`). `TrashCore` parses that container directly — bounds-checked,
cycle-guarded, never throwing — and normalises the firmlink prefix back to a visible
path.

Many items legitimately have **no** record (`rm` and non-Finder deletes never write one),
so a missing original path is normal, not an error.

Verified against real Finder-written `.DS_Store` files on this machine: 160 records
decoded from a 55 KB multi-node store, including a genuine put-back entry.

### Build and install

```bash
# open ArchivePeek.xcodeproj, pick the TrashPeek scheme, ⌘R
xcodebuild -project ArchivePeek.xcodeproj -scheme TrashPeek \
  -configuration Release -derivedDataPath ./.build-trash-release build

cp -R .build-trash-release/Build/Products/Release/TrashPeek.app /Applications/
open /Applications/TrashPeek.app
```

### The core (`Shared/TrashCore`)

Standalone SwiftPM package with a verification CLI:

```bash
cd Shared/TrashCore
swift build && swift test
.build/debug/trashpeek list ~/some/folder      # scan any folder as if it were a trash
.build/debug/trashpeek dsstore ~/.Trash/.DS_Store --all
.build/debug/trashpeek classify ~/file.bin
.build/debug/trashpeek probe                   # can this process read the real Trash?
```

`list`, `dsstore`, `classify`, `measure` and `probe` are read-only.

### Known limits

- The Full Disk Access grant now survives rebuilds (certificate signing, see above) —
  but the grant still has to be given once per machine, and a certificate that is
  removed from the keychain invalidates it again.
- Restoring to the original location **creates missing parent folders**; if that is not
  what you want, restore to a chosen folder instead.
- Deletion date is `addedToDirectoryDate` — macOS stores no explicit deletion timestamp,
  so this is the closest public value.
- 7Z is listed (`SevenZipContainer`). RAR is classified as an archive but `ArchiveCore`
  reports it as unsupported rather than pretending to list it — SWCompression ships no
  RAR reader.

---

## ArchivePeek

### Status

**Working.** Both targets build under Xcode 27 / Swift 6. `ArchiveCore` is verified
against real archives. A Release build is installed in `/Applications` and the Quick
Look extension is registered.

The host app is a **debug harness**, not the product: dropping a file into its window
shows exactly what the preview will render. The real feature is pressing **space** in
Finder. If the app window works but space does not, that is a registration problem,
not a parsing problem.

### What the preview shows

The panel lists what the archive holds, and **picking a file shows what is inside it**:

| Picked file | Shown as |
|---|---|
| Text | the first 512 KB, monospaced, with the rest marked as truncated |
| Image | the picture, decoded through ImageIO and downsampled |
| PDF | the document, through PDFKit |
| Another archive | **its own listing**, and the files in it can be opened in turn |

So a ZIP inside a ZIP is browsable: pick the inner archive, then pick a file in it.
The nesting is recognised by the bytes rather than by the file name, so it works even
when the extension lies. The tree stays on top and the preview sits underneath it.
`TrashPeek` shows the same thing for an archive that is sitting in the trash.

### Build

Open `ArchivePeek.xcodeproj` in Xcode and press **⌘R**.

Signing is ad-hoc ("Sign to Run Locally"), no Apple Developer account needed.
For a distributable build prefer **Release**: Debug builds use a stub executable plus
`*.debug.dylib`, which `quicklookd` may fail to load.

```bash
xcodebuild -project ArchivePeek.xcodeproj -scheme ArchivePeek \
  -configuration Release -derivedDataPath ./.build-final build
```

### ⚠️ Entitlements live in `project.yml`, not in the `.entitlements` files

XcodeGen **overwrites** `*.entitlements` on every `generate` from the `properties` under
`entitlements:`. Editing those plist files by hand looks correct but gets silently reset
to `{}` on the next generate — and a Quick Look extension without
`com.apple.security.app-sandbox` is **silently rejected by `quicklookd`**. Always add or
change entitlements in `project.yml`, then regenerate and rebuild.

Both targets need:

```yaml
entitlements:
  path: ArchivePeekExtension/ArchivePeekExtension.entitlements
  properties:
    com.apple.security.app-sandbox: true
    com.apple.security.files.user-selected.read-only: true
```

Verify after building — the plist on disk is not enough, check the signature:

```bash
codesign -d --entitlements - \
  /Applications/ArchivePeek.app/Contents/PlugIns/ArchivePeekExtension.appex
```

`ENABLE_HARDENED_RUNTIME` is **NO** for ad-hoc signing: it is meaningless without a
real signing identity and can stop `quicklookd` from loading the appex.

### Install and verify the extension

A Quick Look extension only becomes visible to Finder once the app has been registered.
Building is not enough — an app running from Xcode's DerivedData does not count.

```bash
cp -R <path-to-built>/ArchivePeek.app /Applications/   # Release build
open /Applications/ArchivePeek.app                      # registers the extension
pluginkit -a /Applications/ArchivePeek.app/Contents/PlugIns/ArchivePeekExtension.appex
qlmanage -r && qlmanage -r cache
```

Then select any `.zip` in Finder and press **space**.

### ⚠️ Competing extensions steal the ZIP UTI

macOS picks **one** extension per content type and does not document which. On this
machine these all declare `public.zip-archive`:

- `/Applications/ArcZip.app/Contents/PlugIns/ArcZipQuickLook.appex`
- `/Applications/Folder Preview Pro.app/.../Archive Preview Pro Extension.appex`
- `/Applications/ArchivePeek.app/Contents/PlugIns/ArchivePeekExtension.appex`

If space shows another app's preview (or "Open with ArcZip"), turn the others **off**:
**System Settings → General → Login Items & Extensions → Quick Look**, then `qlmanage -r`
and relaunch Finder. To see every extension claiming a UTI:

```bash
for p in /Applications/*.app/Contents/PlugIns/*.appex; do
  /usr/libexec/PlistBuddy -c \
    "Print :NSExtension:NSExtensionAttributes:QLSupportedContentTypes" \
    "$p/Contents/Info.plist" 2>/dev/null | grep -q "zip-archive" && echo "$p"
done
```

### Troubleshooting

Every failure here looks identical — "No valid extension found" or a generic icon.

| Symptom | Usual cause |
|---|---|
| `pluginkit -m` returns nothing | App never launched from `/Applications` |
| `pluginkit -m` prints `unauthorized discovery flag (PKDiscoverAll)` | Query needs a GUI session / entitlement; **not** proof the extension is unregistered. Check System Settings instead |
| `qlmanage -p` says `sandbox initialization failed` | Same — non-GUI shell cannot host a QL sandbox |
| Host app shows "Could not run pluginkit" | Old build. Current code reads stderr and reports `queryBlocked` instead of lying |
| Another app's preview appears | Competing extension for the same UTI, see above |
| Preview panel is blank | `NSExtensionPrincipalClass` does not match the module name, or appex lacks App Sandbox |
| Works for `.zip`, not `.7z` / `.rar` | Those UTIs are declared in the **host app's** Info.plist; re-register after changing them |
| Extension crashes on big archives | Memory ceiling — lower `InspectOptions.maxEntries` |

To force re-registration after any change: `pluginkit -r <old.appex>`, replace the app in
`/Applications`, `pluginkit -a <new.appex>`, `qlmanage -r`, then launch the app once.
Relaunch Finder if it still shows a cached preview.

## The archive core (`Shared/ArchiveCore`)

Standalone SwiftPM package, builds with just the Command Line Tools:

```bash
cd Shared/ArchiveCore
swift build && swift test
.build/debug/apeek ~/Downloads/some.zip
.build/debug/apeek --limit 200 --flat big-archive.tar.gz
.build/debug/apeek cat some.zip notes.txt          # read one file out of an archive
.build/debug/apeek cat --raw some.zip inner.zip > inner.zip
```

- **Formats**: ZIP, TAR, GZIP, BZIP2, XZ, plus `.tar.gz` / `.tar.bz2` / `.tar.xz`. 7Z and
  RAR are recognised and reported as unsupported rather than as corrupt.
- **Two-stage detection**: magic bytes first (512-byte read), extension only as a fallback.
  A `.gz` is decompressed, then re-sniffed to tell a TAR from a single file.
- **Nested archives**: an archive inside an archive is recognised by its bytes, not by its
  name, so it can be opened in turn — a ZIP inside a ZIP shows its own listing, and the
  files in *that* can be opened as well.
- **Metadata only for the listing**: nothing is extracted to show what an archive
  holds. Files are memory-mapped, not read into RAM.
- **One member at a time**: a file inside an archive is only unpacked when it is picked,
  and then only that one file — ZIP is inflated entry by entry (the central directory is
  parsed for it), TAR is read straight out of its 512-byte headers. Opening one small
  text file inside a 2 GB archive costs the size of that text file, not the size of the
  archive. 7Z is solid and can only be decoded as a whole, so it is read in one go and
  refused above 256 MB.
- **Resource guards** (`InspectOptions`): 5,000 entries / 2 GB archive / 512 MB payload /
  64 MB member. Breaching one produces a typed error instead of the extension being killed.
- **Typed failures** that map onto preview states: `.inaccessible`, `.unsupportedFormat`,
  `.unknownFormat`, `.tooLarge`, `.corrupt`, `.encrypted`.
- **AppleDouble filtering**: macOS `tar` injects `._foo` sidecars; they are hidden by
  default and the count is reported.

Verified against real files from `zip`, `tar`, `gzip` and `bzip2`: correct trees for ZIP
and TAR.GZ / TAR.BZ2, single-entry display for bare `.gz`, and clean messages for
truncated archives, encrypted archives, non-archives and missing files.

## Environment notes

- Requires **macOS 14+** (SWCompression 4.9 sets this floor; Quick Look app extensions
  need 13+ anyway). Built against Xcode 27.
- SWCompression is pure Swift with no C dependencies — chosen over `libarchive`, whose
  headers are not guaranteed present in current macOS SDKs.
- `swift test` runs both suites under Xcode; it needs Xcode's XCTest / swift-testing macro
  plugin, which the Command Line Tools do not ship.
- Legacy `.qlgenerator` bundles are ignored on macOS 15+; only app extensions work.
- Deployment target, bundle IDs, signing, entitlements and the UTI declarations all
  live in `project.yml`.
