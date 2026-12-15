# Universal TV Remote — iOS (SwiftUI)

Универсальный пульт для Smart TV по локальной Wi-Fi сети: Android TV / Google TV (Thomson/TCL на прошивках V8-R41KT01, Xiaomi, Sony, Philips), LG webOS, Samsung Tizen и базовое управление UPnP/DLNA.

## Архитектура

Проект построен по принципу **драйверов (plugin architecture)** + MVVM + Swift Concurrency (`async/await`, `AsyncStream`).

```
Sources/
├── App/                     RemoteApp, RootView (автоподключение к последнему ТВ)
├── Core/
│   ├── Models/              TVDevice, RemoteKey, AppShortcut
│   ├── Driver/              TVDeviceDriver + DriverRegistry
│   ├── Discovery/           mDNS, SSDP, классификация устройств, TCP probe
│   ├── Transport/           TLS, WebSocket, Protobuf и TCP framing
│   ├── Security/            X.509 EC P-256, TLS certificate pinning, Keychain
│   └── Storage/             DeviceStore и LogStore
├── Drivers/
│   ├── AndroidTV/           Remote v2 (TLS + Protobuf) и legacy Anymote v1
│   ├── LGWebOS/             SSAP WebSocket, client-key, pointer socket
│   ├── SamsungTizen/        Secure/legacy WebSocket, token, ProcessMouseDevice, IME
│   └── DLNA/                UPnP AVTransport и RenderingControl
└── Features/                Devices, Pairing, Remote, TextInput, Voice, Diagnostics
```

### Драйверы: реализованные возможности

| Возможность | Android TV v2 | Android TV v1 | LG webOS | Samsung Tizen | DLNA |
|---|---|---|---|---|---|
| D-pad / навигация | Да | Да | Да | Да | — |
| Курсор | — | — | Pointer socket | ProcessMouseDevice | — |
| Ввод текста | IME buffer | Текстовые команды | insertText | SendInputString (Unicode/IME) | — |
| Громкость | Да | Да | Да | Vol+/Vol− | RenderingControl |
| Питание | Да | Да | Да | Да | — |
| Каналы | Да | — | Да | Да | — |
| Запуск приложений | Да | Да | Да | Да | — |
| Голосовой поиск | Текст; native voice зависит от прошивки | Текст | Текст | Текст | — |

**Важно:** наличие реализации протокола не означает подтверждённую совместимость со всеми моделями и версиями прошивок. Samsung IME и Unicode-ввод, в частности, требуют проверки на реальном телевизоре; разные поколения Tizen ведут себя неодинаково.

Речь распознаётся на iPhone через Apple Speech framework (ru/en), затем поисковый запрос отправляется телевизору. Возможность распознавания полностью на устройстве зависит от языка, модели iPhone и версии iOS; голосовая функция может требовать интернет. Сами команды управления телевизором отправляются напрямую по локальной сети. Native voice stream Android TV поддерживается не всеми прошивками, поэтому используется текстовый путь как основной.

## Сборка и установка

Исходный проект собирается через XcodeGen и Xcode на macOS. GitHub Actions автоматически запускает XCTest, создаёт **unsigned IPA** и сохраняет его как артефакт. Такой IPA ещё не подписан и напрямую на iPhone не устанавливается.

Для пользователя Windows с бесплатным Apple ID предусмотрен путь sideload через Sideloadly: утилита подписывает IPA локально учётной записью Apple ID и устанавливает его на подключённый iPhone. Бесплатная подпись обычно действует 7 дней, после чего приложение нужно переподписать. Подробности — в [BUILD_IPA.md](BUILD_IPA.md).

## Разрешения iOS

В `project.yml` настроены:

- `NSLocalNetworkUsageDescription` — доступ к локальной сети;
- `NSBonjourServices` — сервисы Android TV Remote, Google Cast, AirPlay, LG и другие;
- `NSMicrophoneUsageDescription` и `NSSpeechRecognitionUsageDescription` — голосовой поиск;
- `NSAppTransportSecurity → NSAllowsLocalNetworking` — сетевой доступ к локальным устройствам.

## Заметки по устройствам

- **Thomson/TCL (V8-R41KT01)** — Android TV; сначала пробуется Remote v2 с PIN-сопряжением. Поддержка зависит от версии прошивки и доступности сервисов Remote.
- **LG webOS** — пользователь подтверждает запрос на ТВ; client-key сохраняется в Keychain. Для курсора используется pointer socket.
- **Samsung Tizen** — сначала пробуется secure WebSocket, затем legacy endpoint при отсутствии закреплённого secure-сертификата. Токен сохраняется в Keychain. Старые поколения могут требовать иной API.
- **Прочие ТВ** — если доступен UPnP/DLNA, возможно базовое управление воспроизведением и громкостью; это не заменяет полноценный фирменный пульт.

## Ограничения и безопасность

- Телефон и ТВ должны быть доступны в одной локальной сети; гостевые сети и client isolation могут блокировать обнаружение и команды.
- Точная громкость Samsung не предоставляется используемым Remote API: доступны шаги Vol+/Vol−.
- Самоподписанные TLS-сертификаты закрепляются по принципу trust-on-first-use (TOFU). Первое соединение требует осторожности: fingerprint ещё не известен приложению.
- Сертификаты, ключи и токены хранятся в Keychain iPhone и не отправляются на сторонние серверы.
- Совместимость с конкретными моделями должна подтверждаться тестами на реальном оборудовании.
