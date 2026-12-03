# Browser isolation

P12.3 keeps a browser pane from reaching native capability. It is additive to
P12.1 so the pane can adopt these pieces when it lands.

- `BrowserIsolationPolicy` blocks `file:`, `javascript:` and `data:` before
  WebKit sees them. HTTP and HTTPS are web content. A short list of external
  schemes (`mailto:`, `tel:`, and similar) is never opened by the page.
  `BrowserExternalSchemeGate` holds a link click until the person confirms it
  and rejects redirects and script navigations, which have no user gesture.
- `BrowserDataStoreKind` and `BrowserDataStoreFactory` give each pane its own
  store. A private pane uses `WKWebsiteDataStore.nonPersistent()`, which writes
  nothing to disk. A normal pane uses `WKWebsiteDataStore(forIdentifier:)` so
  it is separate from `WKWebsiteDataStore.default()` and from other panes.
- `BrowserIsolation.makeConfiguration` is the only configuration a pane should
  build. Its content controller starts and stays empty: no user scripts and no
  script message handlers. `BrowserIsolation.audit` reports a default store or
  any added script so a pane can fail closed.
- `BrowserIsolationUIDelegate` answers camera and microphone requests from a
  per-origin `BrowserPermissionStore`. A new origin is denied. Location is
  always denied: macOS WebKit exposes no public per-site geolocation callback,
  so the app never asks and ships no location usage description. The delegate
  also returns no window for script popups; P12.6 can replace that with a tab
  after a real user gesture.
- `BrowserIsolationNavigationDelegate` cancels blocked and unsupported
  navigations, prompts for external link clicks, and asks the pane's UI through
  `onExternalSchemeConfirmation`. The pane confirms with
  `confirmExternalScheme(open:)`, passing `NSWorkspace.open` only after the
  person agrees.

## Hostile page evidence

`BrowserIsolationChecks` builds a private configuration, loads a page at an
HTTPS origin, and runs its scripts. The page sees no message handler names, its
`postMessage` call throws, a `file:` fetch fails, and `window.open` returns no
window. A later `file:` navigation is cancelled by the delegate.
