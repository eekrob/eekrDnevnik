# Сборка

Android требует JDK 17 и Android SDK 36. В каталоге android выполни ./gradlew lintDebug testDebugUnitTest assembleDebug assembleRelease. iOS требует Mac с Xcode и XcodeGen. Выполни cd ios, xcodegen generate и открой проект eekrDnevnik.xcodeproj. Команда swift test проверяет API и расписание на синтетических ответах.

## GitHub Secrets

| Секрет | Значение |
| --- | --- |
| ANDROID_KEYSTORE_BASE64 | постоянный Android keystore в Base64 |
| ANDROID_KEY_ALIAS | алиас ключа |
| ANDROID_STORE_PASSWORD | пароль хранилища |
| ANDROID_KEY_PASSWORD | пароль ключа |
| IOS_CERTIFICATE_P12_BASE64 | Apple PKCS#12 в Base64 |
| IOS_CERTIFICATE_PASSWORD | пароль PKCS#12 |
| IOS_APP_PROFILE_BASE64 | профиль основного приложения |
| IOS_WIDGET_PROFILE_BASE64 | профиль WidgetKit Extension |

Apple Bundle ID по умолчанию com.eekrob.eekrdnevnik, расширение com.eekrob.eekrdnevnik.widgets. Подпись берёт основной ID из профиля. Оба профиля должны содержать одну App Group. По умолчанию это group.com.eekrob.eekrdnevnik. Для другой группы задай переменную Actions IOS_APP_GROUP. По умолчанию IOS_EXPORT_METHOD равна release-testing для Ad Hoc. Для Development укажи debugging и подходящий сертификат.

В Actions можно запустить Android и iOS отдельно. Для релиза отправь проверенный коммит в ветку вида `release/v0.1.6` или создай тег `v0.1.6` на нужном коммите. Workflow берёт обе сборки из одного коммита и публикует релиз после успешных проверок Android и iOS. При ручном запуске укажи существующий тег.

Релиз содержит два загруженных файла, APK и IPA. Без ключей Android публикуется подписанный ключом CI APK для тестирования. Без профилей Apple публикуется неподписанный IPA. При любой из этих двух ситуаций релиз помечается предварительным. Для обновления Android используй один и тот же ключ.
