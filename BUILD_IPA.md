# Сборка подписанного .ipa — пошагово

## 0. Требования

- macOS 13+ и **Xcode 15+** (из App Store).
- Apple ID (для установки на свой iPhone подойдёт бесплатный аккаунт; для публикации — аккаунт Apple Developer Program).
- iPhone с iOS 16+ в той же Wi-Fi сети, что и телевизор.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen` (нужен для генерации `.xcodeproj` из `project.yml`).

## 1. Генерация проекта

```bash
cd UniversalTVRemote
xcodegen generate        # создаст UniversalTVRemote.xcodeproj
open UniversalTVRemote.xcodeproj
```

## 2. Настройка подписи

1. В Xcode: выберите таргет **UniversalTVRemote** → **Signing & Capabilities**.
2. Включите **Automatically manage signing**.
3. **Team** → выберите свой Apple ID (Add Account…, если не добавлен).
4. **Bundle Identifier**: замените `com.universaltvremote.app` на свой уникальный, например `com.ivanov.tvremote` — бесплатный аккаунт требует уникальный ID.
5. Подключите iPhone кабелем, выберите его как destination (схема запуска слева сверху).

> Бесплатный аккаунт: подпись действует 7 дней, затем приложение нужно пересобрать и переустановить. Платный аккаунт ($99/год) — до года и распределение через TestFlight.

## 3. Пробная сборка на устройство (Run)

1. На iPhone: Настройки → Конфиденциальность и безопасность → Режим разработчика → включить (появится после первой попытки запуска), перезагрузить.
2. На iPhone при запросе доверия к сертификату разработчика: Настройки → Основные → VPN и управление устройством → доверять профилю вашего Apple ID.
3. `Product → Run` (⌘R). Приложение установится и запустится.

## 4. Архив и экспорт .ipa (GUI)

1. Схема запуска: выберите **Any iOS Device (arm64)** (не конкретный iPhone).
2. `Product → Archive`. Дождитесь окончания — откроется окно **Organizer → Archives**.
3. Нажмите **Distribute App**:
   - **Debug** установка на свои устройства: выберите **Debugging** (в новых Xcode — Debug deployment; доступно и с бесплатным аккаунтом).
   - Обычная подписанная сборка: **App Store Connect → Export** (нужен платный аккаунт) или **Custom → Debugging**.
4. На шаге выбора устройств при Debugging-дистрибуции отметьте ваш iPhone.
5. По завершении Xcode предложит сохранить `.ipa` — готово.

## 5. Экспорт .ipa через командную строку (xcodebuild)

```bash
cd UniversalTVRemote

# архив
xcodebuild -project UniversalTVRemote.xcodeproj \
  -scheme UniversalTVRemote \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath build/UniversalTVRemote.xcarchive archive

# экспорт подписанного .ipa
cat > build/exportOptions.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>debugging</string>
    <key>teamID</key>
    <string>ВАШ_TEAM_ID</string>
    <key>compileBitcode</key>
    <false/>
    <key>stripSwiftSymbols</key>
    <true/>
    <key>signingStyle</key>
    <string>automatic</string>
</dict>
</plist>
EOF

xcodebuild -exportArchive \
  -archivePath build/UniversalTVRemote.xcarchive \
  -exportPath build/ipa \
  -exportOptionsPlist build/exportOptions.plist
```

TeamID можно посмотреть в Xcode (Signing & Capabilities → Team → Show Details) или на developer.apple.com → Membership. Готовый файл: `build/ipa/UniversalTVRemote.ipa`.

> Для платного аккаунта укажите `method` = `app-store-connect` (для TestFlight/App Store) или `release-testing`/`ad-hoc` (для устройств из списка).

## 6. Установка .ipa на iPhone

Варианты:

- **Finder (macOS) / iTunes (Windows)**: подключите iPhone кабелем → выберите устройство в Finder → перетащите `UniversalTVRemote.ipa` в раздел «Программы» — установится.
- **Apple Configurator 2** (бесплатно из App Store): iPhone подключить → перетащить `.ipa` на устройство → Install.
- **Xcode**: уже описано в п.3 (`⌘R`).

## 7. Частые проблемы

| Симптом | Решение |
|---|---|
| «Untrusted Developer» при запуске | Настройки → Основные → VPN и управление устройством → доверять профилю Apple ID |
| «Developer Mode required» | Настройки → Конфиденциальность и безопасность → Режим разработчика → Вкл, перезагрузка |
| «No profiles for … were found» / бесплатный аккаунт не подписывает | Проверьте уникальность Bundle ID; в Xcode нажмите Try Again в Signing |
| Приложение перестало запускаться через 7 дней | Пересоберите архив (бесплатная подпись живёт 7 дней) |
| ТВ не находится при сканировании | Проверьте, что iPhone и ТВ в одной Wi-Fi сети; iOS: Настройки → Конфиденциальность → Локальная сеть → разрешить приложению; на некоторых роутерах включите «Multicast/IGMP snooping off» |
| «Разрешите подключение» не появляется на LG/Samsung | ТВ и телефон в разных подсетях или включён «Block external connections» в настройках ТВ |

## 8. Проверка после установки

1. Откройте приложение → «Искать телевизоры».
2. Выберите ТВ → выполните сопряжение (PIN для Android TV, «Разрешить» для LG/Samsung).
3. Проверьте: тап по тачпаду = OK, свайпы = навигация, ползунок/кнопки громкости, запуск YouTube.
4. При проблемах: меню `…` → «Диагностика сети» — покажет доступность локальной сети и открытость портов ТВ.
