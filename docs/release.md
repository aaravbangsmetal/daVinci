# Release runbook

This is the P16.4 runbook for the first public release, `1.0.0`. It prepares
the release; it does not publish one. A tag, GitHub release, update feed or
announcement exists only after every gate below is signed off by its owner in
the release ticket.

The P16.4 checkbox stays unchecked until the release is shipped, free and
source-buildable. The gates in [Before a tag](#before-a-tag) are the remaining
human blockers; [Preparation evidence](#preparation-evidence) records what was
verified locally.

The scripts themselves are described in [Packaging reference](#packaging-reference).
The beta gate and its own checklist are in [Beta](beta.md); this page is the
stable v1 runbook and both must agree on the frozen interfaces.

## Before a tag

| Gate | Owner | Evidence to attach |
|---|---|---|
| P16.3 beta exit: two weeks without a session-loss bug, opt-in builds, no telemetry, reviewed diagnostic bundle | Beta owner | closed P16.3 issue and the [beta](beta.md) log |
| Protocol v1 and saved-layout format frozen; any later change is additive or has a migration | Maintainer and protocol owner | merged v1 contract PR; `docs/protocol.md` says v1; `docs/persistence.md` says schema 1 |
| Config format frozen: `ConfigLoader.schemaVersion` 1, the five keys pinned by the drift test, one-way migration policy | Maintainer and app owner | merged config-contract PR; [beta](beta.md#frozen-interface-generations) table; `docs/getting-started.md` and `macos/README.md` agree |
| Name gate: written trademark clearance opinion for `daVinci`, or the rename is complete | Maintainer | D30 entry in `docs/decisions.md` and the clearance letter |
| No open high-severity security issue; update path reviewed with the release | Security reviewer | `SECURITY.md` review note in the release ticket |
| Release Mac has the Developer ID identity, notarytool profile, Homebrew tap and offline feed signing key | Release manager | credential names recorded in the ticket; no secrets in git |
| Release build carries `DVUpdateFeedURL` and `DVUpdatePublicKey` in its `Info.plist` | Build engineer | `plutil -extract` output from the packaged app |
| Release-profile budgets: recorded power and browser-memory reports pass | QA | `power.json` and `memory.json` with `tests/budgets/run --profile release` |
| Rollback drill re-run for this release | QA | completed [Rollback](#rollback) drill with timestamps |

Known blockers on `main` at preparation time (2026-12-04):

- The beta pins the control handshake at version 0 and config schema 1; P16.4
  still has to declare and freeze protocol v1 after the remaining cross-version
  evidence lands. See [Beta](beta.md#frozen-interface-generations).
- `scripts/bundle` writes neither `DVUpdateFeedURL` nor `DVUpdatePublicKey`, so
  a packaged release has updates disabled. Packaging or a separate contract
  change must supply both before the feed step can work.
- D30 is still a pre-release working name and requires a written clearance
  opinion or a rename before a public release.
- The site is not hosted, no tag or release exists and no rollback drill has
  been run.

Do not move a published tag. A bad release gets a new patch version and a new
tag.

## Version and tag

The shipped identity is the pair passed to packaging:

- `--version 1.0.0` becomes `CFBundleShortVersionString` and the SemVer value
  in the update feed.
- `--build 1` becomes `CFBundleVersion`; it must increase for every published
  build, including a re-cut of the same version.
- The tag is `v1.0.0`, matching the cask and GitHub release URL
  `.../releases/download/v1.0.0/daVinci-1.0.0.zip`.

The release identity has one source: `VERSION` at the repository root. It
holds `version=` and `build=`; `build.zig`, `scripts/bundle`, `scripts/package`
and `davinci version` all read it. `build.zig.zon`'s module `.version` and the
roadmap-generated `CHANGELOG.md` must move in the same commit. Overriding
`--version` or `--build` on the packaging command is for a one-off build only;
a published release edits `VERSION`.

```sh
git switch -c release/v1.0.0 origin/main
# set version=1.0.0 and a new build= in VERSION, then:
# keep build.zig.zon in step and run scripts/gen-changelog
scripts/check
scripts/gen-changelog --check
git commit -m "chore(release): prepare v1.0.0"
```

Only tag a commit that is on `main` and whose hosted `check` passed:

```sh
git tag -s v1.0.0 -m "daVinci 1.0.0" <main-commit>
git push origin v1.0.0
```

## Build the universal artifact

Use the Zig version in `.zig-version`, Apple Command Line Tools and macOS 14 or
later. `scripts/package` builds the daemon and CLI for arm64 and x86_64, joins
each Mach-O with `lipo`, builds both Swift app slices, joins them, and assembles
one `daVinci.app`.

Build twice into separate directories with the same timestamp to prove the
unsigned zip is reproducible:

```sh
export SOURCE_DATE_EPOCH=$(git show -s --format=%ct 'v1.0.0^{commit}')
rm -rf /tmp/davinci-a /tmp/davinci-b
scripts/package --version 1.0.0 --build 1 --unsigned --output /tmp/davinci-a
scripts/package --version 1.0.0 --build 1 --unsigned --output /tmp/davinci-b
shasum -a 256 /tmp/davinci-a/daVinci-1.0.0.zip /tmp/davinci-b/daVinci-1.0.0.zip
```

Both zip hashes must match. The disk image is built by `hdiutil` and is not
bit-for-bit reproducible, so the zip hash is the one that goes in the cask and
the feed. Attach `SHA256SUMS` for the hashes and `BUILD_INFO` for the toolchain
to the release ticket.

## Sign

Store the Developer ID Application identity in the login keychain. The release
command signs the daemon and CLI first, then the app, with `--options runtime`
and an Apple timestamp, and verifies the seal. It fails rather than fall back
to ad hoc signing.

```sh
scripts/package --version 1.0.0 --build 1 \
  --identity "Developer ID Application: Example (TEAMID)" \
  --notary-profile davinci-notary
```

Check the result independently before notarization or upload:

```sh
codesign --verify --deep --strict --verbose=2 zig-out/release/daVinci.app
codesign -dv --verbose=4 zig-out/release/daVinci.app
spctl --assess --type execute -vv zig-out/release/daVinci.app
```

`--no-notarize` is the signed local check and `--unsigned` is the reproducible
build; neither may be published. An ad hoc identity (`-`) cannot be notarized.

## Notarize and staple

Store the notary profile once per release Mac:

```sh
xcrun notarytool store-credentials davinci-notary \
  --apple-id you@example.com --team-id TEAMID --password app-specific-password
```

`scripts/package` submits the app, staples it, builds the zip from the stapled
app, signs the disk image, submits and staples the disk image. Confirm each
notarization returned `status: Accepted` and validate the staples again:

```sh
xcrun stapler validate zig-out/release/daVinci.app
xcrun stapler validate zig-out/release/daVinci-1.0.0.dmg
spctl --assess --type execute -vv zig-out/release/daVinci.app
spctl --assess --type open --context context:primary-signature \
  -vv zig-out/release/daVinci-1.0.0.dmg
```

Record the submission IDs and the result, never the Apple ID password or the
keychain contents. A failed or `Invalid` submission blocks the release.

## Publish the update feed

The feed contract is in [App updates](updates.md). The feed points at the zip,
not the disk image, and must be served over HTTPS.

1. Take `artifact.url`, `sha256` and `size` from the published zip and its
   `SHA256SUMS` file.
2. Write the strict payload with `bundle`, `channel` (`stable`), `version`,
   `build`, `artifact` and optional `notes`. Unknown fields are rejected.
3. Sign the exact UTF-8 payload bytes with the offline Ed25519 key. The public
   key is base64 of its 32 raw bytes. Build the envelope with `format`, base64
   `payload` and base64 `signature`.
4. Verify the envelope with the app's own verifier before upload: a build made
   with the matching public key must show the new version under **Check for
   Updates…**. Reject a mismatch, an oversized envelope or a non-HTTPS URL.
5. Upload the signed envelope to its HTTPS URL and fetch it once with `curl` to
   confirm the bytes and content type match what was signed.

Packaging must put both `DVUpdateFeedURL` and `DVUpdatePublicKey` in the release
`Info.plist`. The current `scripts/bundle` does not, so this step is blocked
until packaging supplies them; environment overrides are only for development.
The feed signing key stays offline and is never committed. Rotating it requires
shipping the new public key in an app update first, because an installed app
cannot verify a feed signed by a key it does not have.

## Publish the release and cask

1. Create a GitHub release for tag `v1.0.0` with the notes from
   [Release notes skeleton](#release-notes-skeleton-davinci-100).
2. Upload `daVinci-1.0.0.zip`, `daVinci-1.0.0.dmg`, `SHA256SUMS`,
   `BUILD_INFO` and the generated `davinci.rb` as assets.
3. Download each asset from the release URL and check it against
   `SHA256SUMS`.
4. Put the generated `davinci.rb` in the Homebrew tap. Its `version` and
   `sha256` must match the published zip.
5. On a Mac with no daVinci state, install with `brew install --cask davinci`,
   launch the app, run `davinci status`, open a pane, then
   `brew uninstall --cask --zap davinci`. Confirm nothing under the release
   paths remains, then reinstall for the upgrade and rollback drills.
6. Publish the update feed only after the release assets resolve.

## Announce and leave pre-release

Publish in this order, after the release and feed work:

1. Remove the pre-release status from `README.md`, `docs/getting-started.md`
   and the product page, and replace "build from source" with the install
   path.
2. Host `site/index.html` with the icon and link the release. Hosting the site
   is part of P16.4.
3. Publish the GitHub release notes as the announcement. This repository defines
   no other announcement channel; do not invent one.
4. Post the version, checksums and known limitations in the release notes, not
   only in chat or a mail thread.

## Rollback

A published version cannot be replaced in place: the updater only moves to a
newer `(version, build)` and never downgrades. Prepare the rollback before the
first upload.

Before publication, rollback is simple: delete the draft release, delete any
unpushed tag, and fix the source.

After publication:

1. Stop distribution first. Replace the feed with the previous signed envelope,
   or make its URL return `404`, and confirm with `curl`. This prevents another
   app from seeing the bad release.
2. Do not delete the GitHub release or its assets. Mark the release as a
   pre-release so the page still explains what happened and the previous zip
   stays available.
3. Ship a fixed release with a higher build number and a patch version. Use the
   normal process in this runbook; never re-point `v1.0.0`.
4. Repair an installed bad build by quitting the app and replacing only
   `daVinci.app`:

   ```sh
   ditto -x -k daVinci-<previous>.zip /tmp/davinci-rollback
   rm -rf /Applications/daVinci.app
   ditto /tmp/davinci-rollback/daVinci.app /Applications/daVinci.app
   open /Applications/daVinci.app
   ```

   User state in `~/Library/Application Support/daVinci` is untouched. For a
   Homebrew install, revert the tap to the previous cask first, then run
   `brew reinstall --cask davinci`.
5. If a signing or feed key is exposed, revoke the certificate through Apple,
   publish a security advisory and rotate the feed key only through an app
   update. Assume installed apps cannot trust a new key they do not carry.
6. Record the timeline, affected builds, the feed action and the repair in the
   release ticket, then update the release notes.

Drill this before every tag on a clean Mac: install the previous release,
publish a test envelope signed with a throwaway key to a staging HTTPS URL,
update to it, withdraw the feed and confirm **Check for Updates…** reports up
to date, then reinstall the previous build and confirm state survives. The
unit checks cover the installer's private previous-bundle restore; the drill
covers the operational feed and manual reinstall paths. A release without a
recorded drill is not ready.

## Release notes skeleton: daVinci 1.0.0

`CHANGELOG.md` is generated from the checked tasks in
[docs/phases.md](phases.md) by `scripts/gen-changelog`. Use it for the
**Changes** list, then copy the skeleton below into the GitHub release and fill
every bracket. Keep the claims to
what the release actually proves.

```markdown
daVinci 1.0.0 is the first public release. It is free, MIT licensed, and
builds from source. Requires macOS 14 or later on Apple silicon or Intel.

## Install
- Homebrew: `brew install --cask davinci`
- Download: `daVinci-1.0.0.zip` (sha256 `[...]`) or `daVinci-1.0.0.dmg`
- From source: follow `docs/getting-started.md` at tag `v1.0.0`

## Highlights
- [Persistent sessions owned by a background daemon]
- [Tabs, splits and browser panes]
- [Remote machines over SSH]

## Changes
- [First release; no upgrade path from a published version]

## Fixes
- [None; first release]

## Known limitations
- [Platforms, programs and gaps from docs/compatibility.md]
- [Daemon crash or reboot still ends running programs]

## Security
- [Signed Developer ID build, notarized and stapled]
- [Updates are user-initiated and signature-checked]
- [Report vulnerabilities through SECURITY.md, not a public issue]

## Verification
- Source commit: `[...]`
- Zig `[...]`, Swift `[...]`
- Zip sha256: `[...]`
- Notarization: `[...]`

## Thanks
- [Contributors and reviewers]
```

## Checklist with owners

Fill the assignee column at release kickoff; a role may cover more than one
line. Do not start a later step until the earlier evidence is linked.

| # | Step | Owner | Evidence |
|---:|---|---|---|
| 1 | Confirm P16.1–P16.3 and P16.4 dependencies on `main` | Release manager | linked closed issues |
| 2 | Record name-clearance decision or finish the rename | Maintainer | D30 update |
| 3 | Freeze protocol v1 and saved-layout/config schemas | Maintainer and protocol owner | contract PRs |
| 4 | Confirm no open high-severity security issue | Security reviewer | review note |
| 5 | Bump version and build, update release notes | Release manager | `chore(release)` commit |
| 6 | Run `scripts/check` and `git diff --check` on the release commit | Build engineer | command output |
| 7 | Run release-profile power and browser-memory checks | QA | passing reports |
| 8 | Build the unsigned zip twice and compare hashes | Build engineer | matching SHA-256 |
| 9 | Sign with Developer ID, hardened runtime and timestamp | Build engineer | `codesign` output |
| 10 | Notarize and staple the app and disk image | Build engineer | Accepted IDs and `stapler validate` |
| 11 | Confirm feed URL and public key are in `Info.plist` | Build engineer | `plutil` output |
| 12 | Sign, verify, upload and fetch the update feed | Release manager | envelope check log |
| 13 | Create the release, upload assets and update the cask | Release manager | release URL |
| 14 | Install, upgrade and `--zap` on a clean Mac | QA | install and uninstall log |
| 15 | Run the rollback drill | QA | drill log |
| 16 | Remove pre-release status from docs and site; host the site | Docs and site owner | public URLs |
| 17 | Publish the announcement and monitor the first week | Announce owner | release URL and issue trail |

Do not check P16.4 in `docs/phases.md` until steps 1–17 are recorded and the
release is actually downloadable. A merged documentation PR is not a release.

## Packaging reference

P14.3 builds one universal app, signs it with a Developer ID, notarizes it,
publishes it through a Homebrew cask and removes all of its state on uninstall.
The scripts are in the repository; publishing a release still needs an Apple
Developer ID certificate, a notarytool keychain profile and a Homebrew tap.

### What the scripts do

| Command | Result |
|---|---|
| `scripts/bundle --profile release ...` | Assembles `daVinci.app` with versioned `Info.plist`, `LICENSE`, notices, the daemon, the CLI and a relative CLI-to-daemon link. |
| `scripts/package --version X.Y.Z` | Builds both architectures, joins them, signs with hardened runtime, notarizes, staples and writes the zip, disk image, checksums and a pinned cask. |
| `scripts/deterministic-zip DIR OUT.zip` | Writes a zip whose bytes depend only on the tree and `SOURCE_DATE_EPOCH`. |
| `scripts/uninstall` | Removes the app, release state, preferences, caches and WebKit data for a manual install. |

The dev loop still uses `scripts/dev` and `scripts/bundle` with the dev profile.
It has its own bundle identifier, state directory and socket, and never touches
a release profile.

### Reproducible universal bundle

`scripts/package` builds `davincid`, `davinci` and the Swift app for arm64 and
x86_64 separately, then joins each Mach-O with `lipo`. Separate builds are used
because SwiftPM needs a full Xcode install for its own universal build, while
the documented toolchain is Command Line Tools. The engine archive is already
universal, so the two client archives are joined before Swift links them.

A fixed `MACOSX_DEPLOYMENT_TARGET`, `ZERO_AR_DATE` and `SOURCE_DATE_EPOCH` (the
last commit time by default) keep the unsigned bundle and the distribution zip
comparable. Two unsigned runs of the same source and toolchain produce the same
zip SHA-256. Developer ID signatures carry an Apple timestamp, so signed
artifacts are intentionally not bit-for-bit identical; signing, notarization
and stapling are the non-reproducible tail.

The release bundle has no `DAVINCI_PROFILE`, state directory or socket
override. `Contents/Resources/bin/davincid` is a relative link to
`Contents/MacOS/davincid`, so the CLI in `Contents/Resources/bin` starts the
bundled daemon without a second copy. The release profile also adds the P14.1
`Contents/Library/LaunchAgents/com.davinci.app.agent.plist`; the dev profile
does not. Homebrew installs the CLI on `PATH`.

### Build an unsigned local artifact

Use this to exercise packaging without an Apple identity:

```sh
scripts/package --version 0.1.0 --build 1 --unsigned
```

Outputs in `zig-out/release/`:

- `daVinci.app`
- `daVinci-0.1.0.zip`
- `daVinci-0.1.0.dmg`
- `davinci.rb` — the cask with the real version and zip checksum
- `SHA256SUMS`
- `BUILD_INFO`

`zig-out/` is generated and ignored. `scripts/package` writes the universal
`libdavinci_client.a` back to `zig-out/lib` because the Swift package links
that path.

### Homebrew cask

[`packaging/homebrew/Casks/davinci.rb`](../packaging/homebrew/Casks/davinci.rb)
installs `daVinci.app`, links `davinci` into Homebrew's bin, unloads the launch
agent and quits the app on uninstall. The repository copy is a shape used by
tests and package generation; `scripts/package` writes the versioned,
checksummed cask into its artifact directory. Put that generated file in a tap
and publish the matching GitHub release assets.

```sh
brew install --cask davinci
davinci status
brew uninstall --cask --zap davinci
```

`--zap` removes `~/Library/Application Support/daVinci`, preferences, caches,
WebKit data and logs as well as the app. A plain `brew uninstall --cask
davinci` removes the app, the CLI link and quits the app but keeps user state.

### Manual install and complete uninstall

A zip or disk image install is just `daVinci.app` in `/Applications`. Add
`daVinci.app/Contents/Resources/bin` to `PATH` to use the bundled CLI; it finds
the daemon through the relative link.

To remove that manual install and every release path:

```sh
scripts/uninstall          # asks first
scripts/uninstall --yes
scripts/uninstall --dry-run
```

The script refuses `/` as a home directory and never removes the development
profile under `daVinci Dev`. It stops the app and daemon first unless
`--no-stop` is given. Homebrew users should prefer `--zap` so Homebrew also
removes its own link.

## Preparation evidence

Recorded on 2026-12-04 from clean `main` at `9f0892d`, before the documentation
change, on a Mac14,2 (Apple M2, 8 GiB, arm64), macOS 26.5.1, Zig 0.17.1 and
Apple Swift 6.1.2. The tree was clean. P16.3 later merged as `d1cd582` without
changing the packaging scripts; the runbook was rebased onto it and the final
check was rerun on the rebased tree.

`act` is not installed on this machine, so the release workflow is not run end
to end here. `tests/release/run` instead parses `.github/workflows/release.yml`,
checks its triggers, runner, timeouts, permissions, the compiler pin, the
documented secret names, and the `VERSION`/`build.zig.zon` agreement, and
executes the workflow's own "Resolve version and publish mode" shell step for a
manual draft, a manual publish, a tag push, an invalid version and an empty
version. It runs inside `scripts/check`. The build, signing, notarization and
publish steps still need the real identity, notary profile, network and release
rights recorded below.

`scripts/check`:

- First run: `fmt-check`, `build`, `forbidden-symbols`, `link-check`,
  `package-tests` passed; `test` failed only the known intermittent
  `spawn-test.test.spawn: missing cwd fails at the spawn step and leaks
  nothing` (`expectNoChildren`, expected -1, found 0).
- Second run: `fmt-check`, `build`, `test`, `forbidden-symbols`, `link-check`,
  `package-tests` passed; `budgets` failed with
  `pacing 60Hz idle frame work p50 us: 10015.5 > 8000.0` and the other five
  pacing metrics near 9.9 ms under a host load average above 18 caused by
  parallel builds. The terminal budget passed (4 metrics, 3.0x recorded p99).
- Final run on the prepared tree: every step passed (`all passed`, exit 0).

`scripts/package --version 1.0.0 --build 1 --unsigned` with separate output
directories:

- Run 1: exit 0 in 558.42 s; wrote `daVinci.app`, zip, dmg, cask,
  `SHA256SUMS` and `BUILD_INFO`.
- Run 2: exit 0 in 14.65 s with Swift caches warm.
- Both zips had SHA-256
  `688edbc0c0d31b8f1bd10c02e4580ebb3b07b16736ef47d9b13b5bdd73374c51`;
  the disk images differed (`936b...289f78` and `1f4d...270d3aa`) because
  `hdiutil` records build time.
- `BUILD_INFO`: `version=1.0.0`, `build=1`,
  `source_date_epoch=1796391152`, `zig=0.17.1`, `swift=Apple Swift version
  6.1.2`.

Not run here: Developer ID signing, notarization, the feed upload, a clean-Mac
install, the release-profile power/memory checks and the rollback drill. They
need credentials and hardware the preparation task does not have, and remain
release-ticket work. No tag, GitHub release or notarization was produced by
this preparation; the release notes skeleton and rollback runbook above are
written but not executed.
