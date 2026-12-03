# Browser loading rules

P12.2 keeps plain HTTP out of native app loads and opens it only to web
content. The dev bundle writes these keys into `Info.plist`:

- `NSAllowsArbitraryLoads` is false, so `URLSession` and other native loads
  keep App Transport Security's TLS rules.
- `NSAllowsArbitraryLoadsInWebContent` is true, so a browser pane can reach a
  development server over HTTP.

`BrowserLoadingPolicy` classifies a URL before it reaches WebKit. HTTP is
allowed as web content and always reports `BrowserSecurity.notSecure`, which
`BrowserSecurityIndicator` displays as **Not secure** with a matching
VoiceOver label. HTTPS is secure. `file:`, `javascript:` and `data:` are
blocked, and confirming external schemes belongs to P12.3.

`BrowserCertificateTrust` is the only certificate exception: it accepts an
explicit user decision for one loopback host for the current session. A new
pane or app session starts empty, another loopback host still asks, and a
non-loopback host is always rejected.

The browser pane (P12.1) uses `BrowserLoadingPolicy.evaluate` before
navigation, applies `BrowserSecurityIndicator` next to its address field, and
asks `BrowserCertificateTrust.decision` from its certificate challenge
handler before choosing a credential.
