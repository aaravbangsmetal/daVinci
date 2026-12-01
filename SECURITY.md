# Security

daVinci is pre-release and has no supported versions.

## Reporting

If **Report a vulnerability** is available on the repository's Security tab, use it. Otherwise open an issue asking for a private contact **without vulnerability details**. Include affected commit, impact and a minimal reproduction in the private report. Do not include real credentials or terminal logs.

## Trust model

| Input | Trust |
|---|---|
| Programs and their output | Untrusted |
| Web pages, popups and downloads | Untrusted |
| Remote daemons, including a friend's Mac | Untrusted |
| Socket data and snapshots | Untrusted until validated |
| Processes of the same macOS user | Can act as that user; not a sandbox boundary |
| Other local users | Must be denied |

## Requirements

- Web pages have no native bridge and cannot control terminals. Certificate errors and permissions are never silently accepted.
- Private browser URLs and data are never persisted.
- Runtime and state directories are `0700`; sockets and files are `0600`.
- Verify every peer's user ID with `getpeereid`. Reject symlinked or foreign-owned runtime paths.
- No network listener. Remote access runs only through the system SSH client; see [remote](docs/remote.md).
- Validate every length before allocation. Bound nesting, sessions, queues, snapshots and images.
- Clipboard reads are denied by default. Multiline or control-character paste is confirmed or bracketed as appropriate.
- Links open only after user action and only for approved schemes.
- Disable terminal image file, temporary-file and shared-memory loading.
- Never restore an arbitrary command automatically. Restore a shell; rerunning a program needs an explicit user rule.
- Logs contain IDs and error codes, never terminal content.
- Automation API access is powerful: it can type commands as the user. Tokens may limit mistakes but do not sandbox a same-user process.
