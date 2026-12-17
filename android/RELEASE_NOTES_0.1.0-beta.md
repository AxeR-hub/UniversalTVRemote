# Universal TV Remote Android beta 0.1.0

Первая beta Android-клиента. Минимальная версия Android — 8.0 (API 26), целевая — API 35.

## Возможности

- Поиск Android TV / Google TV, Samsung Tizen, LG webOS и UPnP/DLNA через локальную сеть; есть ограниченный поиск по подсети и ручное добавление IP.
- Навигационные, системные и медиакоманды, ввод текста и голоса, pointer, ярлыки приложений.
- Сохранённые устройства, избранное и диагностика сети.
- Секреты сопряжения защищены Android Keystore.

## Установка и ограничения

Скачайте APK и установите его на Android-устройство. Если появится запрос, разрешите установку приложений из этого источника. Телефон и телевизор должны быть доступны в одной локальной сети.

Это debug-подписанная beta для sideload-проверки, не сборка для Google Play. Совместимость с моделями телевизоров ещё нужно проверить на реальном оборудовании; детали описаны в [Android README](https://github.com/AxeR-hub/UniversalTVRemote/blob/android-port/android/README.md).

Проверено перед публикацией: `assembleDebug`, `lintDebug`, `testDebugUnitTest`; 10 unit-тестов прошли. Lint-ошибок нет. Сборка не заменяет проверку сопряжения и управления на реальных телевизорах.

---

# Universal TV Remote Android beta 0.1.0

First beta of the Android client. Minimum Android version is 8.0 (API 26); target SDK is 35.

## Included

- Local-network discovery for Android TV / Google TV, Samsung Tizen, LG webOS, and UPnP/DLNA, including bounded subnet scanning and manual IP entry.
- Navigation, system and media controls, text and voice input, pointer controls, and app shortcuts.
- Saved devices, favorites, and network diagnostics.
- Pairing secrets are protected with Android Keystore.

## Install and limitations

Download the APK and install it on an Android device. If prompted, allow installs from this source. The phone and TV must be reachable on the same local network.

This is a debug-signed beta for sideload testing, not a Google Play build. TV-model compatibility still needs real-device validation; see the [Android README](https://github.com/AxeR-hub/UniversalTVRemote/blob/android-port/android/README.md).

Verified before publishing: `assembleDebug`, `lintDebug`, and `testDebugUnitTest`; all 10 unit tests passed and lint reported no errors. A successful build does not replace pairing and control checks on real TVs.
