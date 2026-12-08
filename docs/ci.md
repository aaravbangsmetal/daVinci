# CI workflows

The workflows in `.github/workflows/` use GitHub-hosted arm64 runners.
`check.yml` runs on `macos-26`, because [D34](decisions.md#d34--build-the-app-with-xcode-26-or-later-and-its-macos-sdk)
requires the app to link SDK 26 or later and the older image cannot see the
system glass symbols. The other macOS jobs stay on `macos-15`, which this
repository can allocate; GitHub rejects the `macos-14` arm64 configuration
before any step starts. Each job has a timeout, read-only permissions by
default, a pinned action or a repository script, and only `actions/*` actions.
`check.yml` runs `scripts/check`; `pr-labeler.yml` is covered by
[decision D20](decisions.md#d20--pr-labels-from-file-paths).

| Workflow | Trigger | What it proves | Timeout |
|---|---|---|---:|
| [`release.yml`](../.github/workflows/release.yml) | `workflow_dispatch`, tags matching `v*` | A universal arm64 + x86_64 app packages, signs when credentials exist, and publishes a draft or final GitHub release | 90 min + 10 min |
| [`soak.yml`](../.github/workflows/soak.yml) | nightly at 06:00 UTC, `workflow_dispatch` | The endurance soak and protocol fuzzer run for a bounded time and return their logs | 240 min |
| [`budgets.yml`](../.github/workflows/budgets.yml) | push to `main`, `workflow_dispatch` | The pacing and terminal harnesses stay inside the margins recorded in [`tests/budgets/baselines.json`](../tests/budgets/baselines.json) | 60 min |
| [`docs.yml`](../.github/workflows/docs.yml) | matching pull requests, push to `main`, `workflow_dispatch` | `docs/cli.md` is generated from the shipped help and `davinci --help` still fits one screen | 30 min |
| [`check.yml`](../.github/workflows/check.yml) | every pull request and push to `main` | `scripts/check` passes on arm64 with SDK 26 or later | 60 min |

Only `release.yml` asks for write access, and only in its final job after the
build job has uploaded the artifacts. Everything else runs with
`permissions: contents: read`.

## Check

`check.yml` installs the Zig pin, restores the Zig global cache, reports the
Xcode, SDK and Swift versions, and restores the SwiftPM build cache in
`macos/.build`. It then runs `scripts/check`, whose last step is
`scripts/sdk-check` with `DAVINCI_REQUIRE_SDK26=1`: a job that links an older
SDK fails instead of warning, so the macOS 26 image requirement is enforced by
the log, not the label.

## Release

`release.yml` accepts a `version` and a boolean `publish` from
`workflow_dispatch`, and also runs for a pushed `v*` tag. A manual run is a
draft unless `publish` is true. A tag push publishes the release. The app
version is the tag without its leading `v`; the build number is
`github.run_number`, which increases on every run.

`VERSION` is the release identity. The build job passes the tag or manual
version to `scripts/package`, which also defaults to `VERSION`; the build number
is `github.run_number` so every run is unique. `build.zig` compiles the same
file into `davinci version`.

The build job:

1. Installs the Zig version pinned in `.zig-version` and verifies its SHA-256.
2. Restores `~/.cache/zig` and the SwiftPM build cache in `macos/.build`.
3. Cross-builds `zig build -Dtarget=aarch64-macos` and
   `zig build -Dtarget=x86_64-macos`.
4. Runs `scripts/package`, which builds both Swift slices, joins them with
   `lipo`, writes the zip, disk image, checksums and cask, and uploads them as
   one workflow artifact.

Signing, notarization and stapling are conditional. Without the certificate
secrets the job prints a `::notice::` and calls
`scripts/package --unsigned`; it does not fail. With a certificate but no
notary credentials it signs with `--no-notarize` and prints a notice. With both
it imports the certificate into a temporary keychain, stores a notary profile,
and calls `scripts/package --identity ... --notary-profile ...`. The temporary
keychain and certificate files are deleted on exit. Secrets are passed through
the environment and are never printed.

The release job downloads the artifact, verifies `SHA256SUMS`, and creates the
GitHub release with `gh`. It uploads the zip, disk image, `SHA256SUMS`,
`BUILD_INFO` and `davinci.rb`. It updates an existing release instead of
failing if the tag already has one. `--generate-notes` supplies the notes.

### Release secrets

Set these as repository or environment secrets. All are optional for a build.
The certificate pair enables signing; the notary group enables notarization
only when signing is also enabled.

| Secret | Use |
|---|---|
| `MACOS_CERTIFICATE` | Base64 of the Developer ID Application `.p12` |
| `MACOS_CERTIFICATE_PASSWORD` | Password for that `.p12` |
| `APPLE_ID` | Apple ID for notarization |
| `APPLE_TEAM_ID` | Apple Developer team ID |
| `APPLE_APP_PASSWORD` | App-specific password for `APPLE_ID` |
| `APPLE_API_KEY` | App Store Connect API private key (`.p8` contents), instead of the Apple ID password |
| `APPLE_API_KEY_ID` | API key ID |
| `APPLE_API_ISSUER` | API issuer ID (UUID) |

Use either `APPLE_ID` + `APPLE_TEAM_ID` + `APPLE_APP_PASSWORD`, or
`APPLE_API_KEY` + `APPLE_API_KEY_ID` + `APPLE_API_ISSUER`. The workflow uses
the Apple ID trio when both notary pairs are present. An ad hoc or unsigned
artifact is never notarized. See the [release runbook](release.md#notarize-and-staple)
for the corresponding local commands.

`tests/release/run` validates the workflow without publishing anything. It
parses the YAML, checks triggers, permissions, runners, timeouts, the Zig pin,
the documented secrets and the `VERSION`/`build.zig.zon` agreement, then runs
the workflow's own version-resolution shell step for manual, tag, invalid and
empty inputs. It is part of `scripts/check`. When `act` is installed the script
says so; otherwise it records that the local dry-runs ran instead.

Run a manual draft build with the GitHub CLI:

```sh
gh workflow run release.yml -f version=1.0.0 -f publish=false
gh run watch
```

Publish a tag that already passed `check` on `main`:

```sh
git tag -s v1.0.0 -m "daVinci 1.0.0" <main-commit>
git push origin v1.0.0
```

## Soak

`soak.yml` runs nightly and by hand. The manual inputs are
`endurance_seconds` and `fuzz_seconds`; both default to 1800 and are rejected
outside 60–3600 seconds. The job runs:

```sh
tests/endurance/run --duration "$ENDURANCE_SECONDS" --sample 15 \
  --resize 60 --attach 120
zig build fuzz-protocol -Dfuzz-protocol-seconds="$FUZZ_SECONDS"
tests/bench/run
```

The job stops on the first failure, and the benchmark report is recorded for
comparison. `endurance.log`, `protocol-fuzz.log` and `terminal.json` are
uploaded as the `soak-<run_id>` artifact even when a step fails. The 240-minute
job timeout bounds a manual run.

```sh
gh workflow run soak.yml -f endurance_seconds=1800 -f fuzz_seconds=1800
gh run watch
```

## Budgets

`budgets.yml` runs on every push to `main` and by hand. It first checks the
budget checker's own success and failure cases, then runs the real pacing and
terminal harnesses once and feeds their JSON to `tests/budgets/run`:

```sh
tests/budgets/run --self-test
tests/pacing/run > pacing.json
tests/bench/run > terminal.json
tests/budgets/run --pacing pacing.json --terminal terminal.json
```

The default `ci` profile applies the documented shared-runner margin: the
terminal p99 limit is three times the worst recorded baseline and the pacing
p99 gets a five-times allowance, while the pacing median stays at its target.
The limits live in [`tests/budgets/baselines.json`](../tests/budgets/baselines.json)
and the method is in [Testing](testing.md#pre-release-budgets). The pacing and
terminal reports, the baselines copy and the gate output are uploaded as
`budget-report-<run_id>` even when the gate fails.

```sh
gh workflow run budgets.yml
gh run watch
```

## Docs

`docs.yml` runs for pull requests that touch `docs/`, `scripts/gen-cli-docs`,
`src/cli/` or the workflow itself, and for the same paths on `main`. It:

1. Runs `scripts/gen-cli-docs --check`, which builds the CLI, regenerates the
   `docs/cli.md` help block in a temporary file, checks every option in
   `src/cli/args.zig`, and fails if the checked-in page is stale.
2. Runs `davinci --help` and fails if it has more than 28 newline characters,
   matching the P6.3 one-screen test in `src/cli/help.zig`.

```sh
gh workflow run docs.yml
gh run watch
```

## Dependabot

[`.github/dependabot.yml`](../.github/dependabot.yml) opens a weekly pull
request for GitHub Actions updates only. Review updates as normal changes:
the workflows pin actions by commit, so a version bump is a reviewed edit, not
an automatic merge.

## Local equivalents

Run the same commands locally before pushing:

| Workflow | Local command |
|---|---|
| `check.yml` | `scripts/check` |
| `release.yml` | `tests/release/run`, then `scripts/package --version 1.0.0 --build 1 --unsigned` |
| `soak.yml` | `tests/endurance/run`, `zig build fuzz-protocol`, `tests/bench/run` |
| `budgets.yml` | `tests/budgets/run` |
| `docs.yml` | `scripts/gen-cli-docs --check` and `./zig-out/bin/davinci --help` |

`release.yml` is the only workflow that needs a tag or release permission.
`soak.yml` and `budgets.yml` take tens of minutes and are meant for CI or a
quiet Mac, not the inner development loop.
