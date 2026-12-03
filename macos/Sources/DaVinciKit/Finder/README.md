# Finder (⌘K)

The app-side model for P10.5. One field searches panes, tabs, hidden windows,
recent directories and commands. The layer owns no window/tab/split tree, so it
can land before and independently of that tree; a host supplies a snapshot and
resolves the chosen action.

- `FinderItem` is one row: a stable `FinderItemID`, a `FinderItemKind`, title,
  detail, an optional `FinderShortcut`, searchable keywords and a
  `FinderAction`. Actions name opaque IDs, directory paths or command names.
- `FuzzyMatcher` requires the query to be a subsequence, folding case,
  diacritics and width. Ranking prefers an exact prefix, consecutive runs and
  word starts, and penalises skipped gaps. It returns merged match ranges.
- `FinderIndex` is an immutable snapshot. `search` ranks title matches above
  detail and keyword matches, de-duplicates IDs, and returns at most `limit`
  rows. A title match always outranks a row that only mentions the query.
- `FinderModel` is the field state: query, visible rows and selection. It is a
  value type, so it is testable without AppKit and recomputes the whole list on
  each query change.
- `RecentDirectories` is a bounded newest-first list. Recording an existing
  path moves it to the front, blank paths are ignored, and `finderItems()`
  turns it into directory rows.
- `FinderCommand` is the built-in command catalog with menu-style shortcut
  display (`⌘T`, `⇧⌘D`, `⌃⇥`).
- `FinderSource` is the workspace seam. `finderItems()` returns a fresh
  snapshot; `performFinderAction` resolves the chosen row and returns false
  when it no longer applies. `FinderPanelController` is the ⌘K panel: a search
  field, arrow-key selection, Return to activate, Escape to dismiss, and the
  shortcut shown on each row.
- `FinderWorkspaceSnapshot` composes panes, `TabWorkspace` tabs, hidden
  windows, recent directories and commands into the row order the finder
  shows. `TabWorkspace.finderTabItems()` maps each tab to a row that selects
  it and keeps its directory searchable.

## Wiring the workspace

The pane/tab/window owner conforms to `FinderSource`:

1. Build rows from the live tree, for example `FinderItem.pane(id:title:directory:)`,
   `FinderItem.tab(id:title:detail:)` and `FinderItem.hiddenWindow(id:title:detail:)`,
   append `recentDirectories.finderItems()` and `FinderCommandCatalog.items`,
   then return them from `finderItems()`.
2. In `performFinderAction`, focus the pane, select the tab, show the window,
   send `cd` for a directory (through the pane paste path so the daemon quotes
   and brackets it) or run a command ID.
3. Assign the host to `FinderPanelController.shared.source`; the edit menu's
   **Finder…** item opens it with ⌘K.

The panel never logs or stores query text or terminal content. It keeps only
the current in-memory snapshot.
