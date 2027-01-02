# Third-party notices

## libghostty-vt XCFramework

daVinci fetches the [official 1.0.2 XCFramework](https://release.files.ghostty.org/libghostty-vt/1.0.2/ghostty-vt-1.0.2.xcframework.zip) and uses its universal macOS static library and public headers. The archive's SHA-256 is `15477209ce86ad1c944f217e925c84acf796ecc51aba7a935aaa1a7769890bd6`. Zig verifies the unpacked package's content hash against `build.zig.zon`.

The linked dependency list comes from `deps/libghostty-vt-third-party.json` in the 1.0.2 source release. Zig compiler runtime objects are also present in the macOS archive. The license texts are under [third_party/libghostty-vt](third_party/libghostty-vt/).

| Component | Version | License | Source |
|---|---|---|---|
| libghostty-vt | 1.0.2 | MIT | [Source release](https://release.files.ghostty.org/libghostty-vt/1.0.2/libghostty-vt-1.0.2.tar.gz) |
| Highway | 1.2.0 | Apache-2.0 OR BSD-3-Clause | [Pinned source](https://deps.files.ghostty.org/highway-66486a10623fa0d72fe91260f96c892e41aceb06.tar.gz) |
| simdutf | 9.0.0 | Apache-2.0 OR MIT, with BSD-3-Clause terms for the ISA detection code | [Vendored source](https://github.com/ghostty-org/ghostty/tree/vt-1.0.2/pkg/simdutf/vendor) |
| translate_c helpers | 2.0.0 | MIT | [Pinned source](https://deps.files.ghostty.org/translate_c-02ff0c523fb92a38939b04d0145c4a9602a74d56.tar.gz) |
| uucode | 0.2.0 | MIT AND Unicode-3.0 | [Pinned source](https://deps.files.ghostty.org/uucode-1fb73433bba5d93366c57f23ff2e9d7939746500.tar.gz) |
| Wuffs | 0.4.0-alpha.10 | Apache-2.0 OR MIT | [Pinned source](https://deps.files.ghostty.org/wuffs-7411f488fe2e2c205c3d3b3d28638b7356522930.tar.gz) |
| Zig compiler runtime | 0.17.1 | MIT | [Zig source release](https://ziglang.org/download/0.17.1/zig-0.17.1.tar.xz) |

uucode's notices credit Unicode 18.0.0 data under Unicode-3.0 and [Bjoern Hoehrmann's UTF-8 decoder](https://bjoern.hoehrmann.de/utf-8/decoder/dfa/) under MIT. simdutf credits [Google Fuchsia](https://fuchsia.googlesource.com/fuchsia/) for scalar UTF-8 validation code under Apache-2.0.

## JetBrains Mono

daVinci bundles four static faces of [JetBrains Mono 2.304](https://github.com/JetBrains/JetBrainsMono/releases/tag/v2.304) so the terminal font menu can offer it without a system install. The archive is the official release zip `JetBrainsMono-2.304.zip`, SHA-256 `6f6376c6ed2960ea8a963cd7387ec9d76e3f629125bc33d1fdcd7eb7012f7bbf`.

| File | Face |
|---|---|
| `JetBrainsMono-Regular.ttf` | Regular |
| `JetBrainsMono-Bold.ttf` | Bold |
| `JetBrainsMono-Italic.ttf` | Italic |
| `JetBrainsMono-BoldItalic.ttf` | Bold Italic |

The font is licensed under the SIL Open Font License 1.1, which allows redistribution when the license accompanies the fonts. The license text is at [third_party/fonts/jetbrains-mono/OFL.txt](third_party/fonts/jetbrains-mono/OFL.txt), and `scripts/bundle` copies it next to the fonts in the app bundle.

Project names belong to their owners. Use of a dependency does not imply endorsement.

## Proposed iOS client dependency (P33.2)

[SwiftNIO SSH 0.15.5](https://github.com/apple/swift-nio-ssh/tree/0.15.5),
copyright Apple Inc. and the SwiftNIO project authors, is licensed under the
[Apache License 2.0](https://github.com/apple/swift-nio-ssh/blob/0.15.5/LICENSE.txt).
The [package manifest](https://github.com/apple/swift-nio-ssh/blob/0.15.5/Package.swift)
declares SwiftNIO, Swift Crypto and Swift Atomics. The proposed library is
pending approval. Include the license texts and notices for the resolved
dependency tree with the companion app when integrating it.
