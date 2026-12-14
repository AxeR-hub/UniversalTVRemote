# Universal TV Remote — iOS (SwiftUI)

Универсальный пульт для Smart TV по локальной Wi-Fi сети: Android TV / Google TV (Thomson/TCL на прошивках V8-R41KT01, Xiaomi, Sony, Philips), LG webOS, Samsung Tizen и базовое управление UPnP/DLNA.

## Архитектура

Проект построен по принципу **драйверов (plugin architecture)** + MVVM + Swift Concurrency (`async/await`, `AsyncStream`).

```
Sources/
├── App/                     RemoteApp, RootView (автопереподключение к последнему ТВ)
├── Core/
│   ├── Models/              TVDevice, RemoteKey, AppShortcut
│   ├── Driver/              Протокол TVDeviceDriver + DriverRegistry (фабрика драйверов)
│   ├── Discovery/           mDNS (NWBrowser), SSDP (M-SEARCH через NWConnection UDP),
│   │                        DiscoveryService (классификация: бренд/модель/драйвер)
│   ├── Transport/           TLSSocketConnection (клиентский TLS-сертификат),
│   │                        WebSocketChannel (wss к локальным ТВ), Protobuf-кодек
│   │                        и фрейминг сообщений
│   ├── Security/            SelfSignedCertificate — генерация X.509 (EC P-256) в DER
│   │                        и SecIdentity на устройстве, KeychainStore
│   └── Storage/             DeviceStore (сохранённые ТВ), LogStore (журнал для диагностики)
├── Drivers/
│   ├── AndroidTV/           AndroidTVRemote2Driver (TLS + Protobuf, порты 6466/6467,
│   │                        pairing по PIN, SHA-256 секрет, сертификат в Keychain),
│   │                        AndroidTVLegacyDriver (Anymote v1, client-cert TLS)
│   ├── LGWebOS/             SSAP WebSocket 3000/3001, client-key в Keychain,
│   │                        нативный курсор через pointer socket
│   ├── SamsungTizen/        WebSocket 8001/8002, токен сопряжения в Keychain,
│   │                        pointer через TouchRemote, apps через ed.apps.launch
│   └── DLNA/                UPnP AVTransport/RenderingControl (SOAP), громкость/медиа
└── Features/
    ├── Devices/             Список ТВ, сканирование, ручное добавление по IP
    ├── Pairing/             PIN-ввод (Android TV), prompt-инструкции (LG/Samsung)
    ├── Remote/              Пульт: тачпад/D-pad, громкость, каналы, медиа, apps
    ├── TextInput/           Клавиатура (live-режим) и голосовой поиск
    ├── Voice/               SFSpeechRecognizer (ru-RU/en-US) на стороне iOS
    └── Diagnostics/         Проверка локальной сети, TCP-проба портов, журнал
```

### Драйверы: что поддерживается

| Возможность | Android TV v2 | Android TV v1 | LG webOS | Samsung Tizen | DLNA |
|---|---|---|---|---|---|
| D-pad / навигация | ✅ | ✅ | ✅ | ✅ | — |
| Настоящий курсор | — | — | ✅ (pointer socket) | ✅ (TouchRemote) | — |
| Ввод текста | ✅ (IME buffer) | ✅ | ✅ (insertText) | посимвольно KEY_* | — |
| Громкость | ✅ | ✅ | ✅ + точная | ✅ | ✅ точная |
| Питание | ✅ | ✅ | ✅ | ✅ | — |
| Каналы | ✅ | — | ✅ | ✅ | — |
| Запуск приложений | ✅ | ✅ | ✅ | ✅ | — |
| Голосовой поиск | ✅ (SEARCH + IME, опц. RemoteVoice*) | ✅ (текст) | ✅ (текст) | ✅ (текст) | — |

Голос: речь распознаётся на iPhone (`SFSpeechRecognizer`, ru/en), затем драйвер открывает поиск на ТВ и отправляет текст. Для Android TV v2 дополнительно реализована передача нативного голосового потока (`RemoteVoiceBegin/Payload/End`) через `streamVoice(samples:)` — прошивки принимают её не везде, по умолчанию используется текстовый путь.

## Быстрый старт

1. Установите [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
2. В папке проекта: `xcodegen generate` — появится `UniversalTVRemote.xcodeproj`.
3. Откройте проект в Xcode, выберите команду подписи (Signing & Capabilities → Team).
4. Соберите на устройство или симуляторе.

Подробная сборка подписанного `.ipa` — в **[BUILD_IPA.md](BUILD_IPA.md)**.

## Ключевые разрешения (Info.plist)

Уже прописаны в `project.yml`:

- `NSLocalNetworkUsageDescription` — доступ к локальной сети;
- `NSBonjourServices` — `_androidtvremote2._tcp`, `_androidtvremote._tcp`, `_googlecast._tcp`, `_airplay._tcp`, `_raop._tcp`, `_lge-remote-control._tcp`, `_spotify-connect._tcp`;
- `NSMicrophoneUsageDescription` — голосовой поиск;
- `NSSpeechRecognitionUsageDescription` — распознавание речи;
- `NSAppTransportSecurity → NSAllowsLocalNetworking` — HTTP/WS к локальным IP.

## Заметки по устройствам

- **Thomson/TCL (V8-R41KT01)** — Android TV 9: протокол v2, сопряжение по 4-значному PIN на экране ТВ. Если порт 6467 закрыт, попробуйте legacy-драйвер.
- **LG webOS** — первый запуск: подтвердите запрос на ТВ; `client-key` сохраняется в Keychain, дальше соединение бесшовное. Для курсора используется `getPointerInputSocket`.
- **Samsung Tizen (2016+)** — при первом подключении подтвердите на ТВ; токен из ответа сохраняется и подставляется в URL. Модели 2014–2015 требуют старого API — используйте DLNA-драйвер.
- **Прочие ТВ** — DLNA: воспроизведение/стоп/перемотка и точная громкость через RenderingControl.

## Ограничения

- Приложение работает только в одной Wi-Fi сети с ТВ (локальные порты 1900/5353 UDP, TCP 3000/3001/6466/6467/8001/8002).
- Точная громкость Samsung недоступна (протокол отдаёт только шаги Vol±).
- Сертификаты/токены хранятся в Keychain устройства, никуда не передаются.
