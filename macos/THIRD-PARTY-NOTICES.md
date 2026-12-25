# Third-party components

TeXeed uses the following separately licensed components. TeX distributions are external tools and are not bundled.

| Component | Version | License | Source |
| --- | --- | --- | --- |
| AvalonEdit | 6.3.1.120 | MIT | https://github.com/icsharpcode/AvalonEdit |
| Markdig | 1.1.1 | BSD-2-Clause | https://github.com/xoofx/markdig |
| KaTeX | 0.16.25 | MIT | https://github.com/KaTeX/KaTeX |
| IBM Plex Sans | 3.005 | OFL-1.1 | https://github.com/IBM/plex |
| Cascadia Code and Cascadia Mono | 2407.024 | OFL-1.1 | https://github.com/microsoft/cascadia-code/releases/tag/v2407.24 |
| WpfMath / XamlMath.Shared | 2.1.0 | MIT; embedded fonts: Knuth License and OFL-1.1 | https://github.com/ForNeVeR/xaml-math |
| GitHub Light Default palette (adapted from GitHub Theme) | 6.3.5 | MIT | https://github.com/primer/github-vscode-theme |
| PDFiumCore | 155.0.8057 | Apache-2.0 | https://github.com/Dtronix/PDFiumCore |
| PDFium native binaries | 155.0.8057 | BSD-style and bundled third-party notices | https://github.com/bblanchon/pdfium-binaries |
| .NET / WPF | 10 | MIT and third-party notices | https://github.com/dotnet/wpf |
| Unicode East Asian Width data | 17.0.0 | Unicode License V3 | https://www.unicode.org/Public/17.0.0/ucd/EastAsianWidth.txt |
| vscode-icons (selected explorer icons) | 13.0.0 | MIT | https://github.com/vscode-icons/vscode-icons |
| Noto Emoji artwork | 2.048 | Apache-2.0 | https://github.com/googlefonts/noto-emoji |
| Noto Color Emoji (COLRv1, unmodified) | 2.048 | SIL Open Font License 1.1 | https://github.com/googlefonts/noto-emoji/releases/tag/v2.048 |
| TeXeed Emoji Preview (Noto Emoji monochrome, with presentation mappings; unchanged outlines) | Google Fonts snapshot `8b0a1d0f` | SIL Open Font License 1.1 | https://github.com/google/fonts/tree/8b0a1d0f5983c89bc2b93f1b5fb55f9e252744b5/ofl/notoemoji |
| TeXeed Twemoji Vector (Mozilla Twemoji, converted to COLRv1 with unchanged artwork) | 0.7.0 base | Apache-2.0 (font build); CC BY 4.0 (Twemoji art) | https://github.com/mozilla/twemoji-colr/releases/tag/v0.7.0 |
| Twemoji artwork | 16.0.1 | CC BY 4.0 | https://github.com/jdecked/twemoji |
| emoji-datasource (sprite and sequence data) | 16.0.0 | MIT | https://github.com/iamcal/emoji-data |

Exact transitive versions are recorded in `packages.lock.json`. Redistribution notices from the native PDFium package and license texts are included in the Windows `licenses` directory and in `Contents/Resources/Licenses` of the macOS application.

Emoji artwork attribution and license texts are included in `Assets/Emoji` in the published application. The sprites are resized and combined from the Google- and Twitter-specific clean sheets.

IBM Plex Sans and its license are included in `Assets/Fonts` in the published application.
Cascadia Code, Cascadia Mono and their license are included with the AI prototype and in `Assets/Fonts` in the macOS application.

The optional macOS reference font import uses unmodified Sarasa Gothic 1.0.40 and Adobe Source Han Serif 1.001, both under the SIL Open Font License 1.1. The installer copies their [Sarasa Gothic](licenses/Sarasa-Gothic-OFL.txt) and [Source Han Serif](licenses/Source-Han-Serif-OFL.txt) license texts. The font files are not bundled.

The two tutorial formula SVGs in `src/TeXeed.App/Assets/Tutorial` are generated LaTeX document output containing vector glyph paths. They contain no font files, scripts, or external resources. Regenerate them with `scripts/build-tutorial-math.py` using an external TeX installation and dvisvgm; those development tools are not bundled. Selected vscode-icons explorer SVGs are retained in `src/TeXeed.App/Assets/Explorer` and converted to native WPF drawings by `scripts/build-explorer-icons.py`; their MIT license is included in `licenses/vscode-icons-MIT.txt`.

The macOS bundle carries the runtime, Markdig and theme notices in `Contents/Resources/Licenses`, and the KaTeX license alongside its font and script resources.
