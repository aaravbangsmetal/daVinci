# BrowserPane

A browser pane for the macOS app, using the system WebKit engine. The daemon
never loads a page; this target is linked only by the app.

## Shape

- `BrowserPaneView` is the AppKit surface: back, forward, reload, address,
  find, zoom, inspector and open-in-default-browser controls, plus a page host.
- `BrowserPaneController` owns one page and its state. It can be placed in a
  split like a terminal view, moved to another container without rebuilding the
  page, and restored from `BrowserPaneState`.
- `WebKitBrowserPage` wraps one `WKWebView`. The view is created on first use,
  so layout, restore and a hidden pane do not start a web content process.
- `BrowserAddress` converts typed text to a URL. HTTP(S) and `about:` are
  accepted; `file:`, `javascript:` and other schemes are rejected here.

## Behavior

- A bare host becomes `https://`; `localhost`, `127.0.0.1` and `[::1]` become
  `http://` because development servers usually have no certificate.
- Zoom is bounded to 0.5–3.0 with a 1.25 step; buttons, workspace commands and
  restored panes share the same arithmetic.
- Find calls `WKWebView`'s public find API with wrapping and a next/previous
  direction. Empty queries do nothing.
- The Web Inspector is enabled with `WKWebView.isInspectable`. WebKit has no
  public API to open its inspector programmatically; right-clicking an element
  (or the Develop menu when enabled) opens it.
- Moving a pane moves the same `NSView`; the live page and URL stay.
- Undo-close and split commands belong to P10. The pane supplies
  `snapshotState()` / `restore(_:)` so the workspace can restore it.

## Failure

WebKit runs page content out of process. When that process terminates,
`WebKitBrowserPage` reports it to its own controller only. That pane shows a
full-pane **Reload** overlay and keeps its URL; every other pane is untouched.
The overlay exposes the failure text to VoiceOver and binds Return to Reload.

`BrowserPaneChecks.run` covers address parsing, zoom bounds, lazy creation,
navigation, find, inspector, external opening, crash isolation, reload and
restore in the app test runner.
