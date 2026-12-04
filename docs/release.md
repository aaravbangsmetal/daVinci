# Release packaging

P14.3 builds one universal app, signs it with a Developer ID, notarizes it,
publishes it through a Homebrew cask and removes all of its state on uninstall.
The scripts are in the repository; publishing a release still needs an Apple
Developer ID certificate, a notarytool keychain profile and a Homebrew tap.

## What the scripts do

| Command | Result |
|---|---|
| `scripts/bundle --profile release ...` | Assembles `daVinci.app` with versioned `Info.plist`, `LICENSE`, notices, the daemon, the CLI and a relative CLI-to-daemon link. |
| `scripts/package --version X.Y.Z` | Builds both architectures, joins them, signs with hardened runtime, notarizes, staples and writes the zip, disk image, checksums and a pinned cask. |
| `scripts/deterministic-zip DIR OUT.zip` | Writes a zip whose bytes depend only on the tree and `SOURCE_DATE_EPOCH`. |
| `scripts/uninstall` | Removes the app, release state, preferences, caches and WebKit data for a manual install. |

The dev loop still uses `scripts/dev` and `scripts/bundle` with the dev profile.
It has its own bundle identifier, state directory and socket, and never touches
a release profile.

## Reproducible universal bundle

`scripts/package` builds `davincid`, `davinci` and the Swift app for arm64 and
x86_64 separately, then joins each Mach-O with `lipo`. Separate builds are used
because SwiftPM needs a full Xcode install for its own universal build, while
the documented toolchain is Command Line Tools. The engine archive is already
universal, so the two client archives are joined before Swift links them.

A fixed `MACOSX_DEPLOYMENT_TARGET`, `ZERO_AR_DATE` and `SOURCE_DATE_EPOCH` (the
last commit time by default) keep the unsigned bundle and the distribution zip
comparable. Two unsigned runs of the same source and toolchain produced the
same zip SHA-256. Developer ID signatures carry an Apple timestamp, so signed
artifacts are intentionally not bit-for-bit identical; signing, notarization
and stapling are the non-reproducible tail.

The release bundle has no `DAVINCI_PROFILE`, state directory or socket
override. `Contents/Resources/bin/davincid` is a relative link to
`Contents/MacOS/davincid`, so the CLI in `Contents/Resources/bin` starts the
bundled daemon without a second copy. The release profile also adds the P14.1
`Contents/Library/LaunchAgents/com.davinci.app.agent.plist`; the dev profile
does not. Homebrew installs the CLI on `PATH`.

## Build an unsigned local artifact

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

## Sign and notarize

Store a Developer ID Application identity in the login keychain and a
notarytool profile:

```sh
xcrun notarytool store-credentials davinci-notary \
  --apple-id you@example.com --team-id TEAMID --password app-specific-password
scripts/package --version 0.1.0 --build 1 \
  --identity "Developer ID Application: Example (TEAMID)" \
  --notary-profile davinci-notary
```

The command signs the daemon and CLI first, then the app, with
`--options runtime` and an Apple timestamp. It verifies the seal, notarizes and
staples the app, then signs, notarizes and staples the disk image. It fails if
the identity, profile or checksum is missing; it never silently falls back to
ad hoc signing. `--no-notarize` is available for a signed local check.

## Homebrew cask

[`packaging/homebrew/Casks/davinci.rb`](../packaging/homebrew/Casks/davinci.rb)
installs `daVinci.app`, links `davinci` into Homebrew's bin, unloads the launch
agent and quits the app on uninstall. The repository copy is a shape used by tests and package generation;
`scripts/package` writes the versioned, checksummed cask into its artifact
directory. Put that generated file in a tap and publish the matching GitHub
release assets.

```sh
brew install --cask davinci
davinci status
brew uninstall --cask --zap davinci
```

`--zap` removes `~/Library/Application Support/daVinci`, preferences, caches,
WebKit data and logs as well as the app. A plain `brew uninstall --cask
davinci` removes the app, the CLI link and quits the app but keeps user state.

## Manual install and complete uninstall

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

## Publishing checklist

1. Confirm the tree is clean and `scripts/check` passes.
2. Run `scripts/package` with the release identity and notary profile.
3. Verify `codesign --verify --deep --strict`, `spctl --assess --type execute`
   and `xcrun stapler validate` on the app and disk image.
4. Install the generated cask on a Mac without daVinci state, launch it, run
   `davinci status`, then uninstall with `--zap` and confirm no release path
   remains.
5. Upload the zip, disk image, checksums, build info and generated cask to the
   GitHub release, then update the tap.

Steps 3–4 need a Developer ID identity and a clean Mac; CI intentionally does
not hold those credentials.
