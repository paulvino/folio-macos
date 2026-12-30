[**English**](README.md) · [**Русский**](README.ru.md)

# Folio

A free Mac app for turning HTML text into EPUB books and making existing EPUB files smaller. Designed for reading on Kindle and other e-readers.

**[Download Folio (DMG)](https://github.com/paulvino/folio-macos/releases/download/beta-v1.10.0-28/Folio-1.10.0-28-universal.dmg)** · [What’s new](https://github.com/paulvino/folio-macos/releases/download/beta-v1.10.0-28/NOTES.md) · [All releases](https://github.com/paulvino/folio-macos/releases)

macOS 12 or later · Apple silicon and Intel.

## Features

- Convert supported HTML files to EPUB, preserving chapters, formatting and available illustrations.
- Optimize existing EPUB books for a smaller file size.
- A simple workspace with a large book drop area, automatically detected title and author, and an optional cover from the book or your own image.
- Export books up to 24 MB. Folio warns you if a book cannot safely fit.
- English and Russian interface, in-app beta update checks and local diagnostics.

## Installation

The app uses an ad hoc signature and has no Apple notarization. The DMG is unsigned. Gatekeeper may block the first launch. Build 21 appears as **Folio Beta**. From build 22, use **Folio**. Keep different editions in separate folders.

1. Download the [DMG](https://github.com/paulvino/folio-macos/releases/download/beta-v1.10.0-28/Folio-1.10.0-28-universal.dmg) directly from GitHub using your browser. Avoid copies sent through messaging apps.
2. Open the DMG, drag the app into Applications or a separate folder, eject the disk image, then open the installed app.
3. If macOS warns that the developer cannot be verified, only if you trust the source and accept the risk, open **System Settings → Privacy & Security → Open Anyway** for Folio, then confirm. See [Apple's instructions](https://support.apple.com/en-us/102445).

After an in-app update from builds 19–21, Finder may still show Folio Beta.app. Check the build in About Folio, quit the app, then rename it to Folio.app in Finder only if that name is free.

## Getting started

Drag an HTML file into Folio. Files with a supported book structure are accepted, rather than arbitrary saved web pages. Check the book details, optionally select a cover, and export. You can also drop in an existing EPUB to optimize it. External illustrations are downloaded if available; missing ones can be retried. To work offline, disable external images before opening the HTML. Folio does not support DRM-protected books.

Send the finished EPUB to your reader using your preferred method, such as Send to Kindle. Folio does not send files automatically.

## Feedback

In Help, choose Report a Problem or Suggest a Feature. Review the optional log and send the draft from your email app. You can also save an .eml or use [GitHub Issues](https://github.com/paulvino/folio-macos/issues).

Created by **paulvino** · [MIT License](LICENSE) · [Component notices](Resources/Acknowledgments.txt)
