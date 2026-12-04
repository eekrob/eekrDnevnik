# Архитектура

| Слой | iOS | Android |
| --- | --- | --- |
| API и правила | Sources/Core | Models.kt, DnevnikApi.kt |
| Хранилище | SQLite, Keychain | Room, Android Keystore |
| Интерфейс | SwiftUI, eekrUI | Compose, eekrUI |
| Виджеты | App Group, WidgetKit | Glance, RemoteViews |
| Синхронизация | BGTaskScheduler | WorkManager |
| Системные события | ActivityKit, UserNotifications, App Intents | Notifications, ярлыки, плитка, deep links |

Открытие приложения показывает локальный снимок. TTL недели составляет 10 минут, справочника звонков — 6 часов, дополнительных данных — 20 минут. Кэш изолирован по аккаунту, группе и заведению. Снимок iOS для виджетов публикуется атомарно через App Group без токена и заметок. Пагинация читает сохранённые записи. Временные ошибки получают до двух повторов с паузой.

Обе платформы используют общий файл дизайн-токенов и синтетические ответы из shared/fixtures. Unbounded, Inter и JetBrains Mono встроены в сборки, тексты SIL OFL 1.1 лежат в assets/fonts. AndroidX, Kotlin и Jetpack используют Apache 2.0. XcodeGen используется при сборке, лицензия MIT.
