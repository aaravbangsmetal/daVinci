# Remote browser and files

P17.5 provides the app-side pieces a remote window needs for local browser
panes and file drops. P17.3 supplies the window, machine connection and pane
placement through small protocols; this module never opens a socket itself.

## Browser panes

- `RemoteLoopback` recognizes HTTP(S) URLs whose host is `localhost`, a
  `.localhost` name, any `127/8` spelling or IPv6 loopback. It maps the remote
  service to `127.0.0.1` or `::1` and builds the local URL with the chosen
  local port, keeping the path, query and fragment.
- `RemotePortForwarder` starts one `ssh -L` process per pane and remote origin.
  It prefers the server's own port, asks the kernel for a free port when that
  one is taken, and reports the remap so the UI can show it. The local listen
  address is always `127.0.0.1`. `ExitOnForwardFailure=yes` makes SSH exit
  rather than run without a forward.
- A forward belongs to exactly one pane. `close(pane:)` stops only that pane's
  processes, `close(machine:)` stops one machine's, and `closeAll()` runs on
  app teardown. A refused or failed pane creation stops the forward it had
  already reserved, so no process outlives its pane.
- `RemoteBrowserCoordinator` ties those pieces together. It reuses a pane for
  the same machine and remote origin, otherwise reserves a pane identifier,
  starts the forward and asks the workspace to place the pane.
- `RemoteBrowserProfileStore` maps each SSH destination to a stable UUID and
  `BrowserDataStoreKind.profile`. Two machines therefore never share cookies or
  site data on `localhost`, and the identifier survives a relaunch.

The `RemoteBrowserHost` protocol is the P17.3 seam. It reserves an identifier,
places a pane beside a terminal with the supplied data store, and focuses an
existing pane. Until P17.3 lands, no app window calls this module.

## Files

- `RemoteFileDropPlanner` turns local file URLs and a remote directory into an
  upload proposal. It requires an absolute remote directory with no `.` or
  `..` component, strips path separators and control characters from names,
  and makes duplicate names unique within one drop. Only remote paths are made
  available for pasting.
- `RemoteFileUpload.commands` is one `/usr/bin/scp` argument vector per file.
  Local paths are separate argv words and the remote path is shell-quoted for
  the remote shell.
- `RemoteFileUploadSession` runs those commands one at a time with progress,
  cancellation and a failure status. `upload.pasteText` is inserted only after
  every command succeeds.

The planner is a proposal, not a side effect: the app shows the remote paths
and asks before starting a session. Full SFTP folders and downloads remain
P17.9.

## Versions

- `RemoteVersionBridge` resolves a daemon's opaque `engine_build_id` to the
  current engine, the retained previous engine, or a control/plain-text
  fallback. The previous engine keeps its own isolation key, so its snapshots
  are decoded by the exact build that produced them.
- `RemoteEngineRegistry` holds both builds. An app update moves the old current
  engine into `previous`, so a machine still on the previous release attaches
  instead of being stranded.
- The host loads the requested image; the bridge rejects a missing handle, a
  handle for another build and a handle from another isolation slot. Those
  cases fall back to control and plain text rather than mis-decoding.
- A fallback is not a disconnect. Its named choices are to keep plain text
  (the default, which changes nothing remotely) or install the matching daemon
  (which may restart that daemon and end its sessions).

## Checks

`RemoteVersionBridgeChecks` covers engine-identifier validation, registry
deduplication, current and previous matches, the app-update case, fallback
selection, isolation guards and the named choices.

`RemoteChecks` in the app test runner covers host rejection, loopback
canonicalization, URL rewriting, port conflict and exhaustion, launch failure,
pane reuse and refusal, per-pane and per-machine forward teardown, stable
profiles and corrupt profile maps, unsafe remote directories, duplicate names,
and upload success, command failure, launch failure and cancellation.
