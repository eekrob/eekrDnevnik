# Архитектура eekrCore 0.2

| Слой | iOS | Android |
| --- | --- | --- |
| API и модели | DnevnikClient, Models, AcademicCore | DnevnikApi, Models, AcademicCore |
| Авторизация | LoginBrowser, Keychain | Custom Tabs, Vault/Keystore |
| Хранилище | Storage / SQLite | Room |
| Синхронизация и события | DnevnikStore, SectionSync, EventEngine | DnevnikStore, SectionSync, EventEngine |
| Интерфейс | SwiftUI, eekrUI | Compose, eekrUI, Backdrop |
| Виджеты | Не входят в сборку | Glance, RemoteViews |
| Фоновые задачи | BGTaskScheduler | WorkManager |
| Системные функции | UserNotifications, App Intents, EventKit | Notifications, ярлыки, плитка, deep links |

Сохраняется существующая схема БД и ключи снимков: аккаунт, группа, заведение. Новые поля снимка и настроек имеют значения по умолчанию или optional для чтения данных 0.1.6. Access Token не попадает в снимок. Каждый раздел имеет время попытки, успеха и статус. Отдельно хранятся параметры диапазона для сопоставления событий. История событий сохраняется вместе со снимком до локального уведомления, повторный просмотр одного ответа не генерирует новое событие. Удаление оценки подтверждается только прямым валидным полным массивом оценок за тот же диапазон, аккаунт, заведение и группу; частичный или неоднозначный ответ не считается удалением.

Тестовые контракты, общие JSON fixtures и дизайн-токены находятся в shared. Тайм-ауты системы фоновой работы не обходятся. Android Backdrop 1.0.0 (Apache-2.0) имеет minSdk 21, интеграция использует blur на API 31+ и lens на API 33+, статические поверхности на API 26–30 и при энергосбережении. Glance/RemoteViews не используют шейдеры. iOS 26 использует нативные SwiftUI TabView и glass controls; iOS 17–25 — eekr Glass.

Unbounded, Inter и JetBrains Mono встроены в сборки, лицензии SIL OFL 1.1 находятся в assets/fonts.
