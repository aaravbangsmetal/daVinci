---
name: macos-client
description: Implement daVinci's Swift/AppKit UI, terminal input, CoreText or Metal rendering, accessibility, browser panes, launch agent or app lifecycle.
---

# macOS client

Read `docs/macos.md` and `docs/product.md`.

1. Keep AppKit on the main actor; keep sockets and file work off it.
2. Cross the C boundary with opaque handles. State pointer lifetime; copy callback data before leaving it.
3. Build correct text input before shortcuts: `@preconcurrency NSTextInputClient`, key events sent unencoded to the daemon, marked text, dead keys, layouts and secure entry.
4. Request one latest frame after damage. Stop drawing occluded views. Bound glyph and image caches.
5. Preserve native accessibility roles, names, selection and focus order.
6. Quit detaches. Destructive actions use explicit target and confirmation.
7. For browser panes, follow the WebKit boundary in `docs/macos.md`: no native page bridge, lazy loading, isolated private data and explicit permissions.
8. Test privacy and launch behavior only with a signed installed build, not an Xcode-parented process.

Verify light/dark, full screen, multiple displays/scales, sleep/wake, keyboard layouts, IME, VoiceOver, reduced motion and reconnect. Use original UI and assets.
