# Saved layout

The per-user daemon owns `state.json` under
`~/Library/Application Support/daVinci/`. P4.4 stores the visible model tree.
The persistence module imports the model so it can copy and restore the tree
using the model's types and limits. P5.8 owns daemon lifecycle integration.

## Version 1

The file contains one UTF-8 JSON object. Object keys can appear in any order.
Reject missing required keys, duplicate and unknown keys, invalid UTF-8, and
trailing values. Whitespace is allowed. The maximum file size is 24 MiB and
the maximum JSON container depth is 10 (the outer object is depth 1).
The reader caps complete JSON tokens at 16,384 before materializing objects.

| Object | Required members |
|---|---|
| File | `version` (integer `1`), `windows` (array) |
| Window | `id`, `title`, `active` (tab ID), `tabs` (ordered array) |
| Tab | `id`, `title`, `focus` (pane ID), `zoomed` (boolean), `nodes` (preorder array) |
| Node | `id`, and exactly one payload member: `split` or `pane` |
| Split payload | `axis` (`horizontal` or `vertical`), `ratio` (number) |
| Pane payload | `kind` (`terminal` or `browser`), `title`, `cwd`, `url` (string or null) |

IDs are nonzero 128-bit hexadecimal strings of 32 digits. Readers accept both
cases and writers emit lowercase. Object IDs are unique across the file.
The order of windows and tabs is preserved. Each window has at least one
tab, and its active ID belongs to one of those tabs. In a tab's preorder
array a split is followed by its first subtree and then its second subtree.
There is exactly one root, each split has two children, and focus names a
pane in that tab. Zoom requires a split.

Apply the model's fixed limits for total windows, tabs, panes, split depth
and UTF-8 byte lengths of titles, cwd and URLs. Ratios are finite numbers
in the inclusive range 0.05–0.95 (represented as model f32 values).
Reject NUL in cwd and URL. A terminal URL is null. A private browser pane's
URL is redacted to null before handing the snapshot to the worker. Restore a
redacted browser pane with an empty URL. The snapshot caller must supply
the privacy classification. The model has no privacy field yet.

The snapshot includes only live windows. Restore starts a fresh model
revision sequence and uses fresh cryptographic randomness for new IDs.
Closing records, process state, terminal history and modes, browser
cookies and page contents, and UI window frames stay outside this format.

The only migration input accepted by P4.4 is version 0, a fixture format
with the same fields as v1 except that tabs omit `zoomed`. Migration sets it
to false in memory. No public v0 writer has shipped. Save always writes v1.
An otherwise readable envelope with an unknown version is reported as
unsupported and preserved. The lifecycle caller must avoid saving over it.

## Saved history

The same daVinci directory holds a `history/` child with mode 0700 and one
`0600` regular file per live terminal pane. The file name is the pane's
32-digit lowercase hexadecimal ID followed by `.txt`; the file is owned by the
effective user and has one link. Other files are not read and stale history
files are removed when their pane is no longer live.

Each file starts with the four bytes `DVH1` followed by raw VT text. The text
uses the P2.7 styled formatter with no extras, so it carries characters and SGR
styles but no terminal modes, palette, scrolling region, keyboard modes,
cursor position or cursor style. Save at most 2 MiB of text per pane. If styled
output exceeds that bound, fall back to unwrapped plain text and keep the
newest complete lines instead of splitting an escape sequence.

The pane owner captures at most once every 30 seconds after output changes,
coalesces further changes while a save is outstanding, retries after a failure,
and captures again on a clean stop. Writes use an exclusive temporary file in
`history/`, write all bytes, `fsync`, rename over the pane file and `fsync` the
directory. An interrupted save leaves the previous complete history or the new
one. Never log or return saved contents.

A global switch and a per-window switch both disable saving. A private window
never saves, regardless of either switch. A disabled or private window removes
an older history file for its panes. Browser panes never have history here;
the layout's existing URL privacy rule is unchanged.

On restart, read at most 2 MiB of text plus the header, validate the header,
and feed the text into a fresh terminal before starting a new shell. The
replay ends with an SGR reset and a newline so the new prompt is not styled and
does not share the last history row. Missing, unsafe or corrupt history is
ignored; the pane still gets a fresh shell. Old modes from the previous program
are never restored.

## Ordering and recovery

The daemon's model owner resets a 500 ms monotonic deadline on changes, then
hands an owned snapshot to a single disk worker. Coalesce changes while a
save is outstanding. Retain dirty state after a write failure and retry
after another debounce interval. Live sessions remain available on I/O
failures. The caller provides a dedicated directory owned by the effective
user with mode 0700 and serializes loads, saves and quarantine operations.

The worker opens the directory without following its final symlink and
works relative to that descriptor. It creates an exclusive temporary
regular file in the directory with mode 0600, writes all bytes, syncs the
file, renames it over `state.json`, then syncs the directory. A leftover
temporary file is disposable. With a previous successful save, a writer
process death leaves the previous complete save visible before rename and
the new complete save visible after rename. An interrupted first save
before rename can leave no state file. Durability is acknowledged only
after directory sync.

Open the state file without following symlinks and with `O_NONBLOCK` so a
FIFO cannot block the open. Check that the descriptor refers to a regular
file owned by the effective user with mode 0600 and exactly one link before
reading. Read at most the file size limit plus one byte. Report I/O and
unsafe-file errors without altering the state file.
Rename syntactically or semantically corrupt state to a fresh
`state.json.corrupt` sibling (append a numeric suffix if necessary),
sync the directory and report the quarantine to the caller. Leave existing
backups intact. Expose failure categories without logging saved contents.
