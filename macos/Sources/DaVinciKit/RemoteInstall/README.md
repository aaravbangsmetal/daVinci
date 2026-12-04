# Remote install

P17.2 installs the bundled daemon on another Mac without an administrator
password and without changing anything until the user agrees.

`RemoteInstallController` is transport-neutral. It reads the remote account,
builds a `RemoteInstallProposal` that names the host, version, SHA-256 and
destination, and accepts only a `RemoteInstallConsent` for that exact proposal.
`SSHRemoteInstallTransport` is the default command channel; tests use a scripted
transport. The daemon protocol still travels through `davincid bridge`.

## Install

1. Load the bundled `Contents/MacOS/davincid`, check the size bound, hash it and
   verify its code signature.
2. Refuse anything that is not a fat image containing both `arm64` and
   `x86_64`.
3. Read the remote `uname`, daemon versions, installed hashes and launchd state.
   No write happens in this step.
4. On consent, upload the image to a private staging directory under the
   remote account's `Application Support`.
5. Check the uploaded SHA-256, signature and architectures. A mismatch exits
   before launchd is touched and the staging trap removes the copy.
6. Move the image into `daemons/<version>/davincid`, write the agent plist,
   bootout the old label and bootstrap the `gui/$UID` job. A failed start
   restores the previous plist when one existed.

The remote layout is shown in [docs/remote.md](../../../../docs/remote.md).
Nothing uses `sudo`, writes under `/Applications`, or targets a system launchd
domain. A same-version image with a different hash is refused instead of
replaced.

## Uninstall

Uninstall stops the one agent, verifies the job is gone, removes its plist and
every image under `daemons/`. Window and terminal history stay in place. The
consent value names the versions to remove; if the list changed after the sheet
was built, the controller asks again.

## Testing

`macos/Sources/DaVinciTest/RemoteInstallChecks.swift` covers host and version
validation, fat Mach-O headers, hash and signature gates, consent matching,
failure mapping, script ordering, rollback and the no-`sudo` boundary. The
tests use a scripted transport and a signature stub; they never touch the
current user's launchd domain or network.
