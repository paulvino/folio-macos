# Folio Beta @VERSION@ (@BUILD@) – @STATUS@

@NAME@.dmg

## English

The app is signed ad hoc. Apple has not verified the developer or notarized this build. The DMG is unsigned. Running unverified software can expose your Mac and personal data to malware. Intel and macOS 12.0 are targets, untested on physical hardware.

1. For a public beta, download the original DMG only from the publisher’s confirmed official beta release on GitHub. No official URL has been confirmed yet. Never distribute a PRIVATE rehearsal. Compare the entire output of `shasum -a 256 "@NAME@.dmg"` with the DMG entry in SHA256SUMS for that release. A matching digest checks integrity only. Confirm the source independently. Stop on any doubt or mismatch.
2. Save work and quit Folio Beta. Keep a working backup. Open the DMG, drag Folio Beta.app to Applications and eject the image. Keep the stable Folio.app separate. Open the installed beta in Finder and check About for @VERSION@ (@BUILD@).
3. Only for an unidentified developer warning, if you have verified the source and accept the risk, follow [Apple Support](https://support.apple.com/en-us/102445). After trying to open it, use System Settings → Privacy & Security → Open Anyway for Folio Beta alone, if offered. First launch depends on macOS and device policy. Stop if unavailable or if macOS reports damage or malware. Leave system protections and quarantine intact.
4. @UPDATE_EN@ For manual updates repeat these steps with a newer confirmed beta build. On rejection keep the old app and investigate before retrying.

## Русский

Приложение подписано ad hoc. Apple не проверила разработчика, сборка не нотариализована. DMG без подписи. Запуск связан с риском заражения и утраты личных данных. Intel и macOS 12.0 – целевые платформы, на физическом оборудовании не проверены.

1. Для публичной beta скачайте исходный DMG только с подтвержденной издателем официальной страницы выпуска beta на GitHub. Официальный адрес пока не подтвержден. PRIVATE распространять нельзя. Сверьте все цифры результата `shasum -a 256 "@NAME@.dmg"` со строкой DMG в SHA256SUMS этого выпуска. Сумма проверяет целостность. Отдельно убедитесь в подлинности источника. При сомнении или несовпадении остановитесь.
2. Сохраните работу, закройте Folio Beta и оставьте резервную копию. Откройте DMG, перетащите Folio Beta.app в «Программы» и извлеките образ. Сохраните стабильную Folio.app отдельно. Откройте установленную beta через Finder, сверьте @VERSION@ (@BUILD@) в окне «О Folio».
3. Только при предупреждении о неизвестном разработчике, если доверяете проверенному источнику и принимаете риск, следуйте [инструкции Apple](https://support.apple.com/ru-ru/102445). После попытки запуска в «Системных настройках» откройте «Конфиденциальность и безопасность» и разрешите открытие только Folio Beta, если такая кнопка доступна. Возможность первого запуска зависит от macOS и политики устройства. При отсутствии разрешения или сообщении о повреждении либо вредоносном ПО остановитесь. Сохраните системную защиту и карантин.
4. @UPDATE_RU@ Для ручного обновления повторите шаги с более новой подтвержденной beta. При отказе сохраните прежнее приложение до выяснения причин.
