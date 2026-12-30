# Folio @VERSION@ (@BUILD@) — @PROFILE_EN@ / @PROFILE_RU@

@NAME@.dmg · macOS @MIN_OS@ or later · Intel and Apple silicon.

@SIGN_EN@

@SIGN_RU@

1. Check the DMG in the directory containing SHA256SUMS. Сверьте имя DMG и результат OK. Сумма проверяет целостность файла.

       grep '[.]dmg$' SHA256SUMS | shasum -a 256 -c -

2. Save your work and quit Folio. Drag Folio from the image to Applications and eject the DMG. Keep a working copy until you verify launch. Сохраните работу, закройте Folio. Сохраните рабочую копию, перенесите Folio из образа в «Программы» и извлеките образ.
3. Launch the installed copy. Check About Folio for @VERSION@ (@BUILD@). If macOS blocks launch or cannot verify the developer, stop and record the message. При блокировке Gatekeeper остановитесь и сохраните текст сообщения. [Apple Support](https://support.apple.com/en-us/102445)
4. @UPDATE_EN@ @UPDATE_RU@
