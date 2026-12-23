# Changelog

All notable changes to EverythingMac are recorded here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html) (`MAJOR.MINOR.PATCH`).

## [0.7.2] - 2026-12-23

### Fixed
- The app no longer keeps a processor core busy while idle. Live updates place changed files into the existing order instead of sorting every result again, except in fuzzy searches sorted by relevance. Covered, hidden and minimized windows update when you show them again, closed windows stop working and free their results, and very large busy folders are read less often. [#34](https://github.com/alesloa/everything-mac/issues/34)

## [0.7.1] - 2026-12-20

### Added
- Pin folders to **Favourites** and run **Saved Bookmarks** directly below the folder tree. [#30](https://github.com/alesloa/everything-mac/issues/30)
- Search files on disconnected external drives. Cached results show **Offline** until the drive returns. [#31](https://github.com/alesloa/everything-mac/issues/31)

### Changed
- On battery, the app checks for missed folder changes less often. It skips scheduled saves of an unchanged index and avoids replacing unchanged network share entries.

### Fixed
- Switching power sources no longer keeps delaying the saved index used by the CLI and MCP server.

## [0.7.0] - 2026-12-12

### Added
- Open the new right-hand bookmarks bar with **Shift-Command-B** or the bookmark button next to **Filters**. Search saved bookmarks by name, query, or macro. Click one to run it, or press **Return** to open the first match.
- Save the current search with **+**. Right-click a bookmark to edit or delete it. Each restored window remembers whether its bar was open.

### Changed
- Updated the app icon and added Liquid Glass controls on macOS 26 and later.

### Fixed
- Removed the gap above the status bar and stopped file names from showing through always-visible scrollbars.

## [0.6.3] - 2026-10-27

### Fixed
- CPU use no longer climbs while the app stays open. When the saved file-change checkpoint fell days behind, every launch replayed that history, macOS dropped events during the replay, and the checkpoint never advanced. The app now rebuilds the index once to recover and saves a current checkpoint.
- Case-sensitive searches use the same fast matching and name prefilter as case-insensitive searches, instead of a slow Unicode path that repeated after every live index update.
- Live updates refresh the folder tree and open searches at most every 3 seconds during steady disk activity. A change after a quiet period still appears within 0.2 seconds.
- Re-reading a large folder after a change, such as a browser cache with tens of thousands of files, takes less time.

## [0.6.2] - 2026-10-15

### Added
- A native `everything-mcp` stdio server using the official Swift MCP SDK, with read-only `search_files` and `get_index_status` tools, structured results, and client-neutral setup instructions in [MCP.md](MCP.md).
- MCP process tests for initialization, tool discovery, exact cached metadata, input errors, folder scope, result limits, cache replacement, and clean shutdown.
- Bundle the signed MCP executable with the app when running `scripts/build-dev.sh`, so clients can launch it from the installed app.
- Package the app and MCP helper for Apple Silicon and Intel in a versioned DMG with a SHA-256 checksum and dependency license notices.

### Changed
- Source builds now require Swift 6.2 for the MCP SDK and resolved dependencies. macOS 14 remains the minimum runtime version.

## [0.6.1] - 2026-10-13

### Fixed
- Keep selected folder rows and scroll position stable during background file updates instead of rebuilding an unchanged visible folder tree.
- Retain the last loaded folder tree when a newer publication cancels folder preparation, and skip repeated snapshot notifications.
- Keep collapsed selected branches closed during background refreshes, and restore selected descendant highlights when explicitly reopened.

## [0.6.0] - 2026-10-13

### Added
- Select multiple folders in the native directory tree with Shift-click ranges or Command-click individual selections.
- Exclude folders from the current search through the directory tree's context menu, including searching all indexed folders except `/Volumes`.
- Included folders and exclusions stay visible above the results and persist in tabs, saved searches, and restored sessions. Collapsing the sidebar retains the complete selection.
- Full-query exports, content search, and duplicate searches honor the same included folders and exclusions.

## [0.5.4] - 2026-10-13

### Fixed
- Opening or toggling the folder sidebar while its directory tree loads no longer shrinks the results into a narrow strip or centers the search bar in empty space.
- Results keep the available window height during loading, resizing, empty searches, thumbnail view, and an empty preview pane. The selected drive or folder remains in place.

## [0.5.3] - 2026-10-11

### Fixed
- Collapsing the folder sidebar keeps the selected drive or folder and leaves the current search results in place.
- Tabs, saved searches, and restored sessions retain both the selected location and the sidebar's expanded or collapsed state.
- All Indexed Folders and the selected-path clear button explicitly return the search to the entire index.

## [0.5.2] - 2026-10-11

### Fixed
- The startup drive can be turned off in Settings > Volumes while enabled external drives and selected network shares remain searchable.
- Startup-drive choices persist and invalidate the appropriate index cache; toggling the startup drive retains cached files from offline network shares.
- Closing the folder sidebar clears its location restriction and returns the tab to all indexed folders, retaining the query, filters, and sorting.
- A permanent sidebar toggle beside the search field expands or collapses folders from the same place, with Control-Command-S as a shortcut.
- Restored folder searches show the sidebar so their selected location remains visible.

## [0.5.1] - 2026-10-11

### Fixed
- Normal searches match consecutive filename text by default, so `expo` finds `export.swift` without accepting scattered letters.
- Restored ordinary tabs switch to substring matching once; saved searches, history, sorting, and size filters retain their saved values.
- New searches use Name ordering, and fuzzy matching remains an opt-in with an explanation of its letter-gap behavior.

## [0.5.0] - 2026-10-11

### Added
- A Filters button with multiple file types and strict Over/Under size limits in B, KB, MB, GB, or TB, retained in tabs and saved searches.
- Advanced query operators, regular expressions, metadata predicates, built-in file-type filters, and a visual query builder.
- Scheduled network-share refresh with per-share pause, cancel, manual refresh, and observed progress.
- Multi-file actions, file clipboard and drag-and-drop, copy/move destinations, single and batch rename, Finder Get Info, and guarded undo.
- Quick Look, a preview pane, and visible-result thumbnails with bounded background work.
- Saved searches, reusable query macros and filters, history, independent search tabs and windows, and session restoration.
- A menu bar item, a configurable global shortcut, and indexing after the last window closes.
- Exact query counts, match highlighting, persisted table columns, an indexed folder sidebar, and optional indexed folder totals.
- Portable file catalogs and selected, shown, or full-query exports in CSV, JSON, EFU, TXT, and TSV formats.
- Verified duplicate-file groups and folder comparison using streamed SHA-256 checks, without automatic deletion.
- Optional scoped content search for supported text, source, raw HTML, and PDF text, with cancellation and file-size limits.
- A read-only `everything` command-line tool using the saved index and shared query/export behavior. See [COMMAND_LINE.md](COMMAND_LINE.md).
- An index activity viewer with bounded observed events and actual scan, cache, and network status.
- Swift fuzzy filename search, relevance sorting, single-letter typo tolerance for longer ASCII terms, and a persisted switch back to substring matching.
- Full Disk Access onboarding before the first scan, with settings, relaunch, and continue-without-access actions.
- Opt-in network-volume indexing, background scans, offline cached search, and automatic reconnection using saved keychain credentials.
- Incremental query narrowing that rechecks the complete previous match set when a query extension cannot add matches.
- A background filename dictionary with character bitmaps that filters groups of 64 names and shares matching work across duplicate filenames.
- Memory-mapped index bases, small live-update overlays, streamed atomic cache saves, and background compaction that preserves record IDs and in-flight snapshots.

### Fixed
- Everything is a select-all checkbox, and Files can remain checked alongside specific file categories.
- Simplified the search bar to one Filters popover, with matching options and tabs shown only when multiple tabs are open.
- Native results scroll through every match with bounded row decoding; the status bar reports the full count without a shown-row ceiling.
- Jumping to the bottom prepares its rows independently; live updates keep the visible list until its replacement is ready.
- Cold scans publish coherent discovered-file batches before completion while searches remain independent of the filesystem writer.
- Undo retains edited copies even when an in-place edit preserves the original byte count and restores the exact modification time.
- Saved catalogs restore independently, so a corrupt catalog or mapping does not hide valid catalogs.
- Quick Look requests stay attached to their originating search window and are canceled when that window closes.
- Switching search tabs clears the previous tab's match count and validation error until the new search completes.
- The content-search panel requires a valid filename query before offering scope controls.
- Releasing or restarting the filesystem watcher now stops the previous stream and keeps in-flight callback data alive, preventing callbacks from reading freed memory.
- Concurrent mount-table reads use separate owned buffers; native file icons and file actions are confined to the main actor.
- Result rendering safely handles stale row requests and unsigned file sizes beyond the signed formatter's range without changing their values.
- Searches and file counts no longer queue behind directory reconciliation, network-tree merges, or cache serialization; queries use immutable snapshots on separate workers.
- Superseded searches stop scanning, and serial cache saves retain the last fully applied filesystem-event checkpoint and the snapshot's exclusion fingerprint.
- Live appends and deletions no longer copy the complete published index; canceled filename preparation releases obsolete mapped bases.
- Quitting permission onboarding no longer creates an empty cache that bypasses onboarding next launch.
- Network mount availability no longer invalidates the cached index at launch.
- Outdated network scans cannot reintroduce files excluded by changed settings, and local live indexing does not traverse network trees.
- Selection and open context menus retain their file paths across live refreshes; rebuilt record IDs cannot redirect file actions to another result.
- Superseded rebuilds stop their workers and discard late progress; canceled or failed root scans preserve the last searchable snapshot and safe event checkpoint.
- Incomplete network refreshes preserve known files, complete refreshes replace stale local mount-point entries, and unchanged-rule rebuilds retain offline share entries. Each Connect button mounts only its selected share.
- Live indexing preserves children after access failures, retries incomplete subtrees, handles file/directory replacements, and rejects replaced symlink ancestors.
- Folder exclusions respect path-component boundaries; directory scope lookups reject similarly named outside paths and file nodes.
- Directory lookup and live diffs preserve exact UTF-8 names, including distinct Unicode spellings. Scanned and grafted root sizes and modification dates come from filesystem metadata.
- Cache loading rejects nonregular files without waiting on FIFO writers.
- Unicode wildcard matching, literal query narrowing, fuzzy path typos, canceled whole-word searches, and tied result ordering now retain complete, consistent results.
- TSV exports quote filename delimiters, and unavailable cache modification dates are omitted.

## [0.3.0] - 2026-06-24

### Added
- Menu bar commands. The File, Edit, View, and Help menus now drive search focus (⌘F), sorting, and index rebuild, and a new File ▸ Export writes the current results to a tab-separated file.
- Reworked Settings, split into General, Search, Exclude, and Volumes tabs — with live search preferences, index stats, launch-at-login, a rebuild button, and per-volume and per-folder exclusion controls.
- Match Case and Match Whole Word search options, plus a configurable result limit (it was a fixed 5,000 rows). These, along with the sort order, now persist across launches.
- Exclude the Trash by default (with a toggle), custom excluded folder names, and excluded file patterns such as `*.tmp` or `Thumbs.db`.

### Fixed
- New files in your home folder — Desktop, Documents, Downloads, and the rest — now appear instantly instead of lagging minutes behind. The app watches the macOS Data volume directly, and sweeps the iCloud-backed Desktop/Documents/Downloads folders that don't emit timely filesystem events.
- The window no longer locks up after a minute or so of use. A coalesced "rescan everything under here" filesystem event used to trigger a synchronous walk of the entire disk on the same thread as search, pegging a CPU core and freezing the UI. Deep rescans are now incremental and yield to your searches, and a whole-volume overflow no longer re-walks the whole disk.
- The same folder no longer appears twice — once under `/Users/…` and again under `/System/Volumes/Data/…`. Live indexing was missing an exclusion and could index the Data volume's internal firmlink alias as a duplicate. That's fixed, and any index already carrying these duplicates is detected and rebuilt clean automatically on the next launch.

## [0.2.2] - 2026-06-23

### Fixed
- High CPU during normal use. The live-update watcher re-read a whole directory on every filesystem event, and its per-entry "is this new?" check was a linear scan — so the diff was quadratic, and a big busy folder (like a browser cache) pegged a CPU core. The diff is now linear, and directories whose entries didn't change are skipped entirely (a directory-mtime check), so idle CPU drops to near zero while new, renamed, and deleted files are still picked up.

## [0.2.1] - 2026-06-23

### Fixed
- Indexing no longer hangs when a network share is mounted. The scan used to descend into SMB/NFS shares under `/Volumes` and stall on slow network reads (one mounted share with millions of files froze it indefinitely). Network volumes are now skipped — local volumes only.

## [0.2.0] - 2026-06-23

### Added
- Skip developer folders by default. `node_modules`, `Pods`, `DerivedData`, `.gradle`, `.cargo`, `__pycache__`, `.venv` and similar are left out of the index. Generic names like `build`, `dist`, and `target` are skipped only inside an actual project (a folder that also holds a `Cargo.toml`, `package.json`, `.git`, etc.), so a personal folder you happen to name "build" still shows up in search. Toggle in Settings.
- Skip version-control folders (`.git`, `.hg`, `.svn`) by default, on a separate toggle.

### Fixed
- Runaway CPU that climbed the longer the app stayed open. It no longer re-searches the whole index on every background file change — only when something it indexes actually changes.
- Live updates are more reliable: new files and bulk changes (a `git clone`, an `npm install`) are picked up without thrashing, and deep coalesced filesystem events are no longer missed.
- The on-disk index cache is rebuilt when the exclusion rules that shaped it change, instead of serving a stale index.
- The app now reports its real version (it was hardcoded to `1.0`).

## [0.1.0] - 2026-06-05

### Added
- First public release. Instant filename and folder search across every mounted volume, updating as you type. FSEvents-backed live index, a binary on-disk cache for instant restarts, and right-click actions (Open, Open With, Reveal in Finder, Copy Path/Name, Move to Trash).

[0.7.2]: https://github.com/alesloa/everything-mac/compare/v0.7.1...v0.7.2
[0.7.1]: https://github.com/alesloa/everything-mac/compare/v0.7.0...v0.7.1
[0.7.0]: https://github.com/alesloa/everything-mac/compare/v0.6.3...v0.7.0
[0.6.1]: https://github.com/alesloa/everything-mac/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/alesloa/everything-mac/compare/v0.5.4...v0.6.0
[0.5.4]: https://github.com/alesloa/everything-mac/compare/v0.5.3...v0.5.4
[0.5.3]: https://github.com/alesloa/everything-mac/compare/v0.5.2...v0.5.3
[0.5.2]: https://github.com/alesloa/everything-mac/compare/v0.5.1...v0.5.2
[0.5.1]: https://github.com/alesloa/everything-mac/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/alesloa/everything-mac/compare/v0.3.0...v0.5.0
[0.3.0]: https://github.com/alesloa/everything-mac/releases/tag/v0.3.0
[0.2.2]: https://github.com/alesloa/everything-mac/releases/tag/v0.2.2
[0.2.1]: https://github.com/alesloa/everything-mac/releases/tag/v0.2.1
[0.2.0]: https://github.com/alesloa/everything-mac/releases/tag/v0.2.0
[0.1.0]: https://github.com/alesloa/everything-mac/releases/tag/v0.1.0
