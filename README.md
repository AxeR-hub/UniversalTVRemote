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
│   ├── Security/            X.509 RSA-2048, TLS certificate pinning, Keychain
│   └── Storage/             DeviceStore и LogStore
├── Drivers/
│   ├── AndroidTV/           Remote v2 (TLS + Protobuf) и legacy Anymote v1
│   ├── LGWebOS/             SSAP WebSocket, client-key, pointer socket
│   ├── SamsungTizen/        Secure WebSocket, token, ProcessMouseDevice, IME
│   └── DLNA/                UPnP AVTransport и RenderingControl
└── Features/                Devices, Pairing, Remote, TextInput, Voice, Diagnostics
```

### Драйверы: реализованные возможности

| Возможность | Android TV v2 | Android TV v1 | LG webOS | Samsung Tizen | DLNA |
|---|---|---|---|---|---|
| D-pad / навигация | Да | Да | Да | Да | — |
| Курсор | — | — | Pointer socket | ProcessMouseDevice | — |
| Ввод текста | IME, если поддерживается ТВ | — | insertText | SendInputString (Unicode/IME) | — |
| Громкость | Да | Да | Да | Vol+/Vol− | RenderingControl |
| Питание | Да | Да | Да | Да | — |
| Каналы | Да | — | Да | Да | — |
| Запуск приложений | Да | — | Да | Да | — |
| Голосовой поиск | Через IME, если поддерживается ТВ | — | Текст | Текст | — |

**Важно:** наличие реализации протокола не означает подтверждённую совместимость со всеми моделями и версиями прошивок. Samsung IME и Unicode-ввод, в частности, требуют проверки на реальном телевизоре; разные поколения Tizen ведут себя неодинаково.

Речь распознаётся на iPhone через Apple Speech framework (ru/en), затем текст отправляется в активное поле телевизора. Возможность распознавания полностью на устройстве зависит от языка, модели iPhone и версии iOS, поэтому голосовой функции может требоваться интернет. Команды управления телевизором отправляются напрямую по локальной сети.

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
- **LG webOS** — подключение через WSS на порту 3001. Пользователь подтверждает запрос на ТВ, после чего client-key сохраняется в Keychain. Курсор доступен на моделях, предоставляющих защищённый WSS-канал.
- **Samsung Tizen** — подключение через WSS на порту 8002. Токен сохраняется в Keychain. Модели, предоставляющие только незашифрованный WebSocket, могут быть доступны как DLNA-устройства.
- **Прочие ТВ** — если доступен UPnP/DLNA в той же IPv4-подсети Wi-Fi, возможно базовое управление воспроизведением и громкостью; это не заменяет полноценный фирменный пульт.

## Ограничения и безопасность

- Телефон и ТВ должны быть доступны в одной локальной сети; гостевые сети и client isolation могут блокировать обнаружение и команды.
- Точная громкость Samsung не предоставляется используемым Remote API: доступны шаги Vol+/Vol−.
- Самоподписанный TLS-сертификат впервые сохраняется после успешного сопряжения. Android TV Remote использует сертификат подтверждённого канала сопряжения, если для канала управления ещё нет сохранённого сертификата.
- Сертификаты, ключи и токены хранятся в Keychain iPhone и не отправляются на сторонние серверы.
- Совместимость с конкретными моделями должна подтверждаться тестами на реальном оборудовании.
