# App updates

Updates are user-controlled. The app never checks, downloads or installs a
release on its own; **Check for Updates…** in the app menu starts the whole
flow. A build without a feed URL and public key leaves the item disabled.

## Trust inputs

Packaging supplies two values, in `Info.plist` or the matching environment
override for a development build:

| Meaning | `Info.plist` | Environment |
|---|---|---|
| Signed feed URL (HTTPS only) | `DVUpdateFeedURL` | `DAVINCI_UPDATE_FEED` |
| Ed25519 public key, base64 of 32 raw bytes | `DVUpdatePublicKey` | `DAVINCI_UPDATE_PUBLIC_KEY` |
| Optional beta feed URL (HTTPS only) | `DVUpdateBetaFeedURL` | `DAVINCI_UPDATE_BETA_FEED` |
| Optional beta Ed25519 public key | `DVUpdateBetaPublicKey` | `DAVINCI_UPDATE_BETA_PUBLIC_KEY` |

The user chooses `updates.channel` (`"stable"`, default, or `"beta"`) in
Settings › General. When `"stable"` is selected, `UpdateController` rejects any
signed manifest whose `channel` is not `"stable"`; when `"beta"` is selected, it
reads `DVUpdateBetaFeedURL` / `DAVINCI_UPDATE_BETA_FEED` (falling back to the
primary feed only when neither beta feed URL nor beta public key is set, and
never pairing a beta public key with the stable feed URL) and accepts `"beta"`
or `"stable"` manifests.

Release packaging supplies both in the release `Info.plist`; a build without
them has neither, so it cannot update and makes no update network request.

## Feed

The feed is a bounded JSON envelope. `payload` is base64 of the UTF-8 JSON
document below; `signature` is base64 of the 64-byte Ed25519 signature over the
exact decoded payload bytes.

```json
{
  "format": 1,
  "payload": "<base64>",
  "signature": "<base64>"
}
```

The signed payload is strict: unknown fields are rejected.

```json
{
  "bundle": "com.davinci.app",
  "channel": "stable",
  "version": "0.2.0",
  "build": 2,
  "artifact": {
    "url": "https://example.com/daVinci-0.2.0.zip",
    "sha256": "<64 lowercase hex>",
    "size": 12345678
  },
  "notes": "Optional release notes."
}
```

Limits: envelope 256 KiB, payload 64 KiB, release notes 4 KiB, artifact 1 GiB,
and no field may exceed its fixed width. The version follows Semantic
Versioning 2.0.0 ordering. The artifact URL must be HTTPS. The signature is
checked before any field is read, so a malformed or unsigned document cannot
influence a download.

## Install

1. Compare `(version, build)` with the running app; equal or older is **up to
   date**, and a different bundle identifier is rejected.
2. After the user chooses the release, download to a temporary directory and
   verify the size and SHA-256 from the feed.
3. Extract with the system `ditto` on the same volume as the app.
4. Require exactly one real `.app` directory, no symlink that leaves the
   bundle, the feed's bundle identifier, version and build, and a valid code
   signature from the same team as the running app.
5. Atomically replace only the app bundle, keeping the old bundle as a rollback
   until the new one reads back correctly.

The updater has no daemon, PTY or session API. It never signals, stops or
restarts `davincid`, so a build running in a pane keeps running while the app
bundle is replaced. The new app image is used on the next launch. Daemon
replacement is P14.5.
