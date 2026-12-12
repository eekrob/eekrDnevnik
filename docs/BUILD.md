# Сборка 0.2.0

Android: JDK 21, Android SDK 36, Gradle Wrapper, Kotlin 2.2.21, Compose BOM 2025.11.00. Минимальная версия ОС — API 26. Выполни в android:
```bash
./gradlew lintDebug testDebugUnitTest assembleDebug assembleRelease
```

iOS: macOS с Xcode 26+ и XcodeGen, deployment target iOS 17. В ios:
```bash
xcodegen generate
swift test
```
Из корня проекта после генерации проекта: `bash scripts/ios-archive.sh`. Без параметров создаётся неподписанный IPA. В сборке только приложение; App Intents остаются внутри приложения.

## Подпись

| Секрет | Значение |
| --- | --- |
| ANDROID_KEYSTORE_BASE64 | постоянный Android keystore в Base64 |
| ANDROID_KEY_ALIAS | имя ключа |
| ANDROID_STORE_PASSWORD | пароль хранилища |
| ANDROID_KEY_PASSWORD | пароль ключа |
| IOS_CERTIFICATE_P12_BASE64 | Apple PKCS#12 в Base64 |
| IOS_CERTIFICATE_PASSWORD | пароль PKCS#12 |
| IOS_APP_PROFILE_BASE64 | один профиль основного приложения |

Профиль iOS проверяется на срок действия, Team ID, допустимый Bundle ID и соответствие сертификату. Bundle ID извлекается из профиля; wildcard используется только если покрывает стандартный идентификатор. Не требуется App Group или профиль расширения. Переменная IOS_EXPORT_METHOD: release-testing для Ad Hoc, debugging для Development. Сертификат и профиль не коммитить. Для персонального/enterprise профиля CI проверит подпись, но не выложит подписанный файл с приватными идентификаторами устройств; вместо него создаст unsigned IPA. Подпись локально возможна тем же скриптом.

PR строятся без персональных секретов подписи. Проверяются Swift и Kotlin, Lint, общие fixtures, дизайн-токены, основные контракты и структура IPA. Android smoke запускается на API 26 и матрице API 30/31/32/33/36. Успешный smoke не заменяет физическое тестирование.

Публикация — только после завершения требований и проверок: ветка release/v0.2.0 или тег v0.2.0 у проверенного коммита. В GitHub Releases кладутся только APK и IPA; симулятор, отчёты и диагностические файлы — в Actions. Тестовая подпись APK и unsigned IPA означают prerelease. Не переставлять опубликованную метку.


### Android OCR

Tesseract4Android 4.9.0 собирается через ограниченный репозиторий JitPack. Задача prepareOcrModels скачивает только русскую и английскую модели tessdata_fast из закреплённого коммита, проверяя размер и Git object hash. Модели и LICENSE входят в APK; во время распознавания сеть не нужна. При первой сборке необходим доступ к JitPack и raw.githubusercontent.com. [Tesseract4Android](https://github.com/adaptech-cz/Tesseract4Android), [модели](https://github.com/tesseract-ocr/tessdata_fast/tree/87416418657359cb625c412a48b6e1d6d41c29bd). Лицензии моделей и движка — Apache 2.0; зависимости нативного движка перечислены в upstream.


### Два варианта iOS (0.2.2)

Для Lite: `cd ios && xcodegen generate`, затем из корня `bash scripts/ios-archive.sh`. Только этот вариант принимает существующие три секрета подписи одного профиля.

Для Live: `python3 scripts/ios-live-project.py && (cd ios && xcodegen generate --spec project-live.yml)`, затем из корня `EEKR_IOS_LIVE=1 bash scripts/ios-archive.sh` без секретов подписи. Основной IPA с расширением .live выдаётся неподписанным; подпиши приложение и расширение совместимыми профилями. CI проверяет ровно одно расширение Live, а для Lite отсутствие расширений.
