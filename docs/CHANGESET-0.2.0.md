# Отчёт о разработке 0.2.0

Это отчёт о ветке разработки, а не подтверждение стабильного релиза. Основа: release/v0.1.6 и codex/roadmap-design-study на 5e7fbca; main на 9a188f0. [Draft PR #2](https://github.com/eekrob/eekrDnevnik/pull/2). История и старые релизы сохранены.

## Реализованные группы изменений

- Native iOS/Android: сохранение архитектуры и текущего учебного хранилища; дополнительные совместимые поля снимков и общие JSON fixtures.
- Dnevnik API: документированные маршруты, ID строкой или числом, точное разрешение групп и заведений, раздельные статусы, обработка 401/403/404/429/5xx, ограничение повторов и сохранение кэша. Полные сопоставимые ответы нужны для подтверждения удаления оценки.
- Успеваемость: карусель, журнал за период, отдельные итоги, официальный средний балл при наличии, расчётный иначе, сведения о работе и дате выставления, экспорт PNG/PDF/CSV. События посещаемости связаны с конкретными уроками.
- События: история и защита от ложных удалений, фильтры, поиск, архив, закрепление, избранное, история изменений, связанная запись из кэша.
- Уведомления: независимые типы, категории, профили, тихие часы, privacy, сводки, напоминания о границах занятий и известных переменах; отсутствие обещания мгновенного push.
- eekrUI: 22 блока, порядок, плотность главной, реальный предпросмотр, темы, Android Backdrop 1.0.0, адаптивный NavBar, настройки качества и fallback.
- iOS: отсутствие WidgetKit, App Group и ActivityKit; App Intents, локальные напоминания, календарь; подпись одним профилем, неподписанный IPA.
- Android: сохранены виджеты, режимы и таймер-уведомление.
- Файлы и Study: SHA-256, персистентная история загрузок, PDF-скан и iOS OCR, интервальные карточки, Pomodoro, защищённый обмен локальными записями между ОС.

## Проверка и безопасность

[Успешная промежуточная ревизия Android](https://github.com/eekrob/eekrDnevnik/actions/runs/48579151105): lint, тесты, APK, запуски на API 26/30/31/32/33/36. [Успешная промежуточная ревизия iOS](https://github.com/eekrob/eekrDnevnik/actions/runs/48579151060): 23 теста, симулятор, IPA без Widget Extension. Для последующего HEAD см. [Actions](https://github.com/eekrob/eekrDnevnik/actions). Результаты предыдущего SHA не означают прохождение тестов последнего SHA. Снимки в README взяты из предыдущей проверенной ревизии.

Общие проверки: scripts/check-contracts.py, scripts/check-themes.py, синтаксис bash и JSON. Токены — Keychain/Keystore, запрет перенаправлений с токеном на другой хост, защита CSV, настройки приватности уведомлений, зашифрованный экспорт локальных записей. См. [SECURITY.md](../SECURITY.md). Полноценный внешний аудит, тесты на реальном аккаунте и физических устройствах не проводились.

## Ограничения и условия выпуска

Не все 43 требования завершены. См. [STATUS.md](STATUS.md) и [ROADMAP.md](ROADMAP.md). Реальный аккаунт колледжа, физический iPhone и LiveContainer недоступны; отдельные UI-варианты, полная матрица графической производительности/батареи, расширенное резервное копирование файлов, диапазонное возобновление загрузок и OCR на Android требуют продолжения. Не объявлять стабильный v0.2.0 и не менять существующие теги до окончания проверок.

## Дополнения от 11 декабря

- Исправление Swift type-checker экспорта журнала и новая полноценная проверка UI журнала на симуляторах.
- Четыре режима, сортировки/фильтры, официальные средние и посещаемость по прямому открытию журнала, аналитика и симуляция исправления оценки.
- Параметры карусели, категории/сортировка ленты, день доставки и индивидуальные уведомления, локальные сроки, получение стабильного релиза GitHub.
- Опциональные стеклянные переключатели, ползунки, диалоги, эластичный индикатор, системное снижение графического качества.
- Файловый перенос до 8 МиБ, локальное OCR рус/англ через Tesseract4Android с закреплёнными моделями, проверенный Range/If-Range и native URLSession resumeData, группировка вложений; синтетическая Android OCR instrumentation.
- Диагностика доступности хранилища, фоновых задач, разрешений и графики. Состояние реального устройства не заменяется демонстрационными данными.

Промежуточная ревизия 747d6c5 прошла [iOS](https://github.com/eekrob/eekrDnevnik/actions/runs/48679922225) с IPA и симулятором. Последующие ревизии и их фактические результаты см. в Actions. Физический iPhone с LiveContainer, кабинет учащегося Дневник.ру и реальная проверка возобновления на файловом сервере требуют отдельного тестирования. Не заявлять их как пройденные.

## Список изменений относительно main

A — добавлено, M — изменено, D — удалено, R — перемещено.

| Статус | Файл |
|---|---|
| A | `.github/dependabot.yml` |
| M | `.github/workflows/android.yml` |
| M | `.github/workflows/ios.yml` |
| M | `.github/workflows/release.yml` |
| M | `CHANGELOG.md` |
| M | `README.md` |
| M | `SECURITY.md` |
| M | `android/app/build.gradle.kts` |
| A | `android/app/src/androidTest/java/com/eekrob/eekrdnevnik/OcrDeviceTest.kt` |
| M | `android/app/src/main/AndroidManifest.xml` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/AcademicCore.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/AcademicScreens.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/AnalyticsScreen.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/DesignScreens.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/Diagnostics.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/DnevnikApi.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/DnevnikWidget.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/HomeworkDownload.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/JournalScreen.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/LiquidGlass.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/LocalOcr.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/MainActivity.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/Models.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/ReleaseScreen.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/ScheduleExport.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/ScheduleOptions.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/Store.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/StudyBackup.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/StudyFilePreview.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/StudyFiles.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/StudyScreens.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/StudyWorkspace.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/SystemFeatures.kt` |
| M | `android/app/src/main/java/com/eekrob/eekrdnevnik/Ui.kt` |
| A | `android/app/src/main/java/com/eekrob/eekrdnevnik/VaultScreen.kt` |
| A | `android/app/src/main/res/drawable/ic_mark_midnight.xml` |
| A | `android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_midnight.xml` |
| A | `android/app/src/main/res/mipmap-anydpi-v33/ic_launcher_midnight.xml` |
| A | `android/app/src/main/res/values/icon_colors.xml` |
| A | `android/app/src/test/java/com/eekrob/eekrdnevnik/AcademicCoreTest.kt` |
| M | `android/app/src/test/java/com/eekrob/eekrdnevnik/ApiCompatibilityTest.kt` |
| M | `android/app/src/test/java/com/eekrob/eekrdnevnik/CoreTest.kt` |
| M | `android/settings.gradle.kts` |
| M | `docs/API.md` |
| M | `docs/ARCHITECTURE.md` |
| M | `docs/BUILD.md` |
| A | `docs/CHANGESET-0.2.0.md` |
| M | `docs/INSTALL.md` |
| M | `docs/ROADMAP.md` |
| M | `docs/STATUS.md` |
| A | `docs/screenshots/android-dashboard-020.webp` |
| A | `docs/screenshots/android-schedule-020.webp` |
| A | `docs/screenshots/ios-dashboard-020.webp` |
| A | `docs/screenshots/ios-schedule-020.webp` |
| D | `ios/App.entitlements` |
| M | `ios/Package.swift` |
| A | `ios/Sources/App/AcademicScreens.swift` |
| A | `ios/Sources/App/AnalyticsScreen.swift` |
| A | `ios/Sources/App/Assets.xcassets/AppIcon-Midnight.appiconset/Contents.json` |
| A | `ios/Sources/App/Assets.xcassets/AppIcon-Midnight.appiconset/Icon.png` |
| M | `ios/Sources/App/DesignScreens.swift` |
| A | `ios/Sources/App/DiagnosticsScreen.swift` |
| M | `ios/Sources/App/DnevnikApp.swift` |
| M | `ios/Sources/App/DnevnikStore.swift` |
| A | `ios/Sources/App/DocumentScan.swift` |
| M | `ios/Sources/App/EekrUI.swift` |
| A | `ios/Sources/App/JournalScreen.swift` |
| M | `ios/Sources/App/ReleaseScreen.swift` |
| A | `ios/Sources/App/ScheduleOptionsScreen.swift` |
| M | `ios/Sources/App/ScheduleScreen.swift` |
| A | `ios/Sources/App/StudyExport.swift` |
| M | `ios/Sources/App/StudyFiles.swift` |
| M | `ios/Sources/App/StudyScreens.swift` |
| A | `ios/Sources/App/StudyWorkspaceScreen.swift` |
| M | `ios/Sources/App/SystemFeatures.swift` |
| A | `ios/Sources/App/VaultScreen.swift` |
| D | `ios/Sources/App/WidgetProfilesScreen.swift` |
| A | `ios/Sources/Core/AcademicCore.swift` |
| M | `ios/Sources/Core/DnevnikClient.swift` |
| A | `ios/Sources/Core/HomeworkDownload.swift` |
| M | `ios/Sources/Core/Models.swift` |
| A | `ios/Sources/Core/StudyBackup.swift` |
| D | `ios/Sources/Core/WidgetSnapshot.swift` |
| M | `ios/Sources/Intents/StudyIntents.swift` |
| D | `ios/Sources/Live/LiveController.swift` |
| D | `ios/Sources/Live/StudyActivity.swift` |
| D | `ios/Sources/Widgets/ActivityWidget.swift` |
| D | `ios/Sources/Widgets/DnevnikWidgets.swift` |
| D | `ios/Sources/Widgets/WidgetProvider.swift` |
| A | `ios/Tests/AcademicCoreTests.swift` |
| M | `ios/Tests/ApiCompatibilityTests.swift` |
| M | `ios/Tests/CoreTests.swift` |
| D | `ios/Widgets.entitlements` |
| M | `ios/project.yml` |
| M | `scripts/android-artifacts.sh` |
| A | `scripts/android-smoke.sh` |
| A | `scripts/check-contracts.py` |
| A | `scripts/check-themes.py` |
| M | `scripts/ios-archive.sh` |
| M | `scripts/ios-smoke.sh` |
| A | `shared/api-specification/backup.md` |
| M | `shared/api-specification/models.md` |
| M | `shared/design-tokens/eekr.json` |
| A | `shared/fixtures/academic-api.json` |
| A | `shared/fixtures/academic-events.json` |
| A | `shared/fixtures/analytics.json` |
| A | `shared/fixtures/homework-attachments.json` |
| A | `shared/fixtures/study-backup-v2.json` |
| A | `shared/fixtures/study-backup.json` |
