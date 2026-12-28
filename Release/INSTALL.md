# Folio 1.10.0 (21) – private installation / частная установка

Folio-1.10.0-21-universal-PRIVATE-ADHOC.dmg · macOS 12.0 target · Intel and Apple silicon. Physical macOS 12.0 unverified. Приложение подписано ad hoc, нотариализация Apple отсутствует. Запуск на macOS 12.0 требует проверки.

1. Check the DMG in the directory containing SHA256SUMS. Сверьте имя DMG и результат OK. Сумма проверяет целостность файла.

       grep '[.]dmg$' SHA256SUMS | shasum -a 256 -c -

2. Save your work and quit Folio. Drag Folio from the image to Applications and eject the DMG. Builds ≤12 need manual replacement. Keep a working copy until you verify launch. Сохраните работу, закройте Folio. Для сборок до 12 включительно требуется ручной переход. Сохраните рабочую копию, перенесите Folio из образа в «Программы» и извлеките образ.
3. Launch the installed copy. Check About Folio for 1.10.0 (21). If macOS blocks launch or cannot verify the developer, stop and record the message. При блокировке Gatekeeper остановитесь и сохраните текст сообщения. [Apple Support](https://support.apple.com/en-us/102445)
4. Sparkle updates are disabled in PRIVATE. For a future public install use a verified Developer ID release notarized by Apple. В PRIVATE обновления отключены. Для публичной установки потребуется отдельный подписанный и заверенный Apple выпуск.
