# Public alpha and launch notes

daVinci is published as an open-source public alpha, not as a supported product. The goal is for people to read it, build it, try it, break it, file issues, fork it and send patches.

## What "public" means for this project

- The repository and documentation are public.
- Source builds are the supported path: Zig 0.17.1 and the macOS 14 SDK, see [getting started](getting-started.md).
- GitHub releases may carry unsigned or ad-hoc builds later, and any updater is based on GitHub releases. There is no signed or notarized binary, no app store listing and no website download today.
- The protocol and configuration format are pre-1.0 and may change. Version pins and migration notes are in the repository.

## Honest known gaps

- **The app UI is still being built.** Core terminal rendering, input, tabs, splits, selection, copy/paste, find, settings and window chrome work; polish and day-to-day ergonomics are ongoing.
- **SSH and remote machines are experimental.** The transport, remote install, file transfer and machine windows are implemented and tested in-process, but there has been no real two-Mac proof run. Reports from people with a second Mac are especially valuable.
- **Dogfooding is the community's job right now.** There is no internal two-week, five-developer pilot. Every "I went back to another terminal because..." report is a valid issue.
- **No signing, notarization or auto-update verification.** Do not assume the app will pass Gatekeeper from a release asset; build from source.
- **No telemetry.** Nothing phones home. Diagnostics are local and user-reviewed.

## How the last roadmap items are read here

- **P11.6 dogfood:** the project is dogfooded by its users in public; issues are triaged as they arrive.
- **P17.8 remote proof:** the automated disconnect proof is merged; a real two-Mac report is requested from contributors rather than blocking the public alpha.
- **P16.3 beta:** measured as a source-buildable, documented public repository with an issue path and a release checklist.
- **P16.4 first public release:** measured as the repository and source builds being public with release notes, not as a signed product launch.

## Contributing where it helps most

1. Build from source on a clean machine and report anything that fails.
2. Try the app for a day and file the first thing that makes you go back to another terminal.
3. Protocol and model tests are pure Zig and run anywhere; the UI is Swift and macOS-only.
4. Remote/SSH feedback from a second Mac is the highest-value report right now.
5. Review pull requests; every task has a PR with recorded evidence.
