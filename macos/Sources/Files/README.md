# Files

The local listing model for P29.1. It has no views: the Files pane (P29.3) and
the agent tools (P29.5) both read from it.

- `LocalFileListing` is an actor that lists one folder off the main thread and
  publishes a `ListingSnapshot` after each load, option change or watched
  change. A reload overtaken by a newer one is discarded.
- `ListingOptions` and `FileListingArranger` sort (name, size, modified, kind),
  filter by typed text and hide or show hidden files. Names sort Finder-style,
  and directories can stay first in both directions.
- `DirectoryWatcher` uses FSEvents and reports only changes directly inside the
  folder, coalesced over 0.2 s.
- Symlinks are never followed. Names are untrusted: they are shown and compared,
  never joined into a path elsewhere, and are never logged.

Run the checks with `macos/Sources/Files/run-tests.sh`.
