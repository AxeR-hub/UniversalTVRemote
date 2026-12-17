# Universal TV Remote for iOS

[Русский](#русский) · [English](#english)

> **Android beta 0.1.0:** a native Android client is available in [`android/`](android/). It includes discovery and driver implementations for Android TV Remote v1/v2, Samsung Tizen, LG webOS, and UPnP/DLNA, plus remote controls, supported text/voice input, pointer controls, app shortcuts, saved devices, favorites, and diagnostics. Compatibility has not yet been confirmed on real TVs across vendors. Download the APK from [GitHub Releases](https://github.com/AxeR-hub/UniversalTVRemote/releases) and see [`android/README.md`](android/README.md) for build instructions and limits.

## Русский

> **Android beta 0.1.0:** нативный клиент находится в [`android/`](android/). В коде есть поиск и драйверы Android TV Remote v1/v2, Samsung Tizen, LG webOS и UPnP/DLNA, команды пульта, поддерживаемый ввод текста и голоса, pointer, ярлыки приложений, сохранённые устройства, избранное и диагностика. Совместимость с телевизорами разных марок ещё не подтверждена. APK доступен в [GitHub Releases](https://github.com/AxeR-hub/UniversalTVRemote/releases); инструкции по сборке и ограничения описаны в [`android/README.md`](android/README.md).

Приложение-пульт для управления Smart TV с iPhone через локальную Wi-Fi сеть. Проект находится в стадии **публичного бета-тестирования**: сборка, автоматические тесты и основной сценарий проверены, но совместимость с разными моделями телевизоров ещё предстоит подтвердить.

> **Проверено на реальном телевизоре:** Thomson на Android TV 9, прошивка `V8-R41KT01-LF1V364.009097` (UnionTV). Проверка других марок и моделей на реальном оборудовании пока не проводилась. Реализация драйвера или успешные unit-тесты сами по себе не подтверждают совместимость с конкретным телевизором.

## О проекте

Universal TV Remote — независимый эксперимент энтузиаста, выросший из обычного бытового раздражения: хотелось управлять телевизором с телефона, но многие опробованные приложения в бесплатной версии были перегружены рекламой, а некоторые работали нестабильно или не подключались к телевизору. Вместо ещё одного приложения с навязчивыми баннерами автор решил разобраться в протоколах Smart TV и попробовать сделать простой пульт для повседневного использования.

Проект развивается как открытый эксперимент: здесь можно проверять идеи, находить ошибки и постепенно расширять поддержку телевизоров. Сейчас это публичная beta, совместимость вручную проверена только на Thomson Android TV.

**Автор идеи и проекта:** AxeR-hub. **AI-ассистент разработки:** Codex.

## Статус бета-версии

- Работают подключение к проверенному Thomson, основные команды пульта, ввод текста с телефона и голосовой ввод в активное поле ТВ.
- Интерфейс пульта остаётся на месте при открытии экранной клавиатуры.
- Центр джойстика отправляет команду OK / Enter.
- **Известная проблема:** кнопки настроек телевизора и выбора источника не открывают соответствующие меню на проверенной модели. Эти функции пока считаются неподдержанными.
- Поддержка Android TV / Google TV, LG webOS, Samsung Tizen и DLNA реализована в коде в разной степени, но пока не подтверждена на соответствующих реальных устройствах.

Пожалуйста, сообщайте о найденных ошибках через [Issues](https://github.com/AxeR-hub/UniversalTVRemote/issues). В отчёте укажите модель телефона и версию iOS, модель телевизора, версию ОС/прошивки, шаги воспроизведения и ожидаемый результат. Не прикладывайте пароли, PIN-коды сопряжения, токены или другие секреты.

## Возможности

- Поиск телевизоров в локальной сети и подключение к ним.
- Экранный пульт с навигацией, OK, Home, Back и медиакомандами.
- Синхронный ввод текста с телефона в активное поле телевизора, если телевизор поддерживает соответствующий протокол.
- Голосовой ввод через Apple Speech framework.
- Подключение через драйверы для Android TV Remote, LG webOS, Samsung Tizen и базовое управление совместимыми UPnP/DLNA-устройствами.

Доступность команд и ввода текста зависит от модели, поколения ОС, прошивки, настроек сети и открытого приложения на телевизоре.

## Скачать и установить бета-версию

1. Откройте раздел [Releases](https://github.com/AxeR-hub/UniversalTVRemote/releases) и выберите нужную предварительную версию.
2. Скачайте IPA, приложенный к релизу.
3. Подпишите IPA для своего iPhone через [AltStore](https://altstore.io/) или [Sideloadly](https://sideloadly.io/) с помощью собственного Apple ID. Бесплатную подпись обычно нужно обновлять примерно раз в 7 дней.
4. Подключите iPhone и телевизор к одной Wi-Fi сети, откройте приложение и разрешите доступ к локальной сети.
5. Найдите телевизор и выполните сопряжение. Для Android TV введите PIN, показанный на экране телевизора.

Подробная инструкция по установке на Windows, ограничениям бесплатной подписи, сборке и проверке устройства находится в [BUILD_IPA.md](BUILD_IPA.md). Бесплатная подпись Apple ID обычно действует 7 дней, после чего IPA нужно подписать и установить заново.

## Сборка и проверки

Проект использует SwiftUI, Swift Concurrency и XcodeGen. Для локальной сборки требуется macOS с Xcode и XcodeGen. GitHub Actions проверяет Privacy Manifest, запускает XCTest в iOS Simulator и собирает неподписанный IPA. Для сборки в облаке можно зарегистрироваться на [Codemagic](https://codemagic.io/): новым аккаунтам может быть доступен пробный период или бесплатные минуты/дни сборки; актуальные условия зависят от аккаунта и тарифа.

```bash
brew install xcodegen
xcodegen generate
xcodebuild test -project UniversalTVRemote.xcodeproj \
  -scheme UniversalTVRemote \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO
```

CI и симулятор не заменяют проверку на настоящем телевизоре. См. [план ручной проверки](BUILD_IPA.md#проверка-бета-версии).

## Безопасность и сеть

- Телефон и телевизор должны быть доступны в одной локальной сети. Гостевая Wi-Fi сеть и client isolation могут блокировать поиск и команды.
- Сопряжение и сетевые запросы выполняются напрямую между iPhone и телевизором; сервер проекта для управления не используется.
- Ключи, сертификаты доверия и токены подключённых устройств хранятся в Keychain iPhone.
- Не публикуйте диагностические данные, если они содержат адреса устройств или иную личную информацию.
- О проблеме безопасности сообщайте приватно владельцу репозитория, не публикуя рабочие секреты в Issue.

## Лицензия

Файл лицензии пока не добавлен. Публичность репозитория не означает разрешение свободно копировать, изменять или распространять код. Лицензию добавим отдельно после выбора владельцем проекта.

## Состав проекта

```text
Sources/
├── App/          запуск приложения и корневой экран
├── Core/         модели, обнаружение устройств, транспорт, безопасность и хранилище
├── Drivers/      Android TV, LG webOS, Samsung Tizen и DLNA
└── Features/     устройства, сопряжение, пульт, ввод текста, голос и диагностика
Tests/            unit-тесты протоколов, сопряжения, безопасности и пульта
```

---

## English

Universal TV Remote is an iPhone app for controlling Smart TVs over a local Wi-Fi network. It is in **public beta**: the app builds and automated tests run, but compatibility still needs to be confirmed across real TV models.

> **Tested on real hardware:** a Thomson TV running Android TV 9, firmware `V8-R41KT01-LF1V364.009097` (UnionTV). Other brands and models have not yet been tested on real hardware. Having a driver in the code or passing unit tests does not guarantee compatibility with a specific TV.

### About this project

Universal TV Remote is an independent experiment started by a TV-tech enthusiast after a familiar frustration: they wanted a simple way to control a TV from a phone, but many free remote apps they tried were crowded with ads, while others were unreliable or would not connect at all. Rather than build another ad-heavy remote, the author decided to explore Smart TV protocols and see if a practical everyday remote could be made.

The project is an open experiment: ideas can be tested, bugs reported, and TV support expanded over time. It is currently in public beta and has been manually tested only with a Thomson Android TV.

**Project creator:** AxeR-hub. **AI development assistant:** Codex.

### Beta status

- Connecting to the tested Thomson TV, core remote controls, phone-to-TV text input, and voice input in an active TV text field work.
- The remote layout stays in place while the iPhone keyboard is open.
- Tapping the joystick center sends OK / Enter.
- **Known issue:** the TV settings and input-source buttons do not open their menus on the tested TV. These functions are currently unsupported.
- Android TV / Google TV, LG webOS, Samsung Tizen, and DLNA drivers exist to varying degrees, but have not been validated on their respective real devices.

Please report bugs through [GitHub Issues](https://github.com/AxeR-hub/UniversalTVRemote/issues). Include your phone model and iOS version, TV model and firmware, reproduction steps, and expected behavior. Do not include passwords, pairing PINs, tokens, or other secrets.

### Features

- Discover and connect to TVs on your local network.
- On-screen remote with navigation, OK, Home, Back, and media controls.
- Send text from the phone to the TV's active text field when supported by the TV protocol.
- Voice input using Apple Speech framework.
- Drivers for Android TV Remote, LG webOS, Samsung Tizen, and basic control of compatible UPnP/DLNA devices.

Available commands and text input depend on the TV model, OS generation, firmware, network configuration, and the app currently open on the TV.

### Download and install the beta

1. Open [GitHub Releases](https://github.com/AxeR-hub/UniversalTVRemote/releases) and choose a pre-release.
2. Download the attached IPA.
3. Sign the IPA for your iPhone with your own Apple ID using [AltStore](https://altstore.io/) or [Sideloadly](https://sideloadly.io/). Free Apple ID signing typically needs to be refreshed about every 7 days.
4. Connect the iPhone and TV to the same Wi-Fi network, launch the app, and allow local network access.
5. Discover your TV and pair it. For Android TV, enter the PIN shown on the TV screen.

See [BUILD_IPA.md](BUILD_IPA.md) for the detailed Windows installation guide and manual test plan. GitHub Actions IPAs are unsigned and cannot be installed directly without signing.

### Build and checks

The project uses SwiftUI, Swift Concurrency, and XcodeGen. Local builds require macOS, Xcode, and XcodeGen. GitHub Actions validates the Privacy Manifest, runs XCTest in the iOS Simulator, and creates an unsigned IPA. For cloud builds, you can sign up at [Codemagic](https://codemagic.io/); new accounts may receive a trial period or a limited amount of free build time. Availability and terms depend on the account and current plan.

```bash
brew install xcodegen
xcodegen generate
xcodebuild test -project UniversalTVRemote.xcodeproj \
  -scheme UniversalTVRemote \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO
```

CI and the simulator do not replace testing with a real TV. See the [manual beta test plan](BUILD_IPA.md#проверка-бета-версии).

### Security and networking

- The phone and TV must be reachable on the same local network. Guest Wi-Fi and client isolation can block discovery and commands.
- Pairing and control traffic go directly between the iPhone and TV; the app does not use a project server for remote commands.
- Device keys, trust certificates, and tokens are stored in the iPhone Keychain.
- Avoid publishing diagnostic data that may expose device addresses or other private information.
- Report security issues privately to the repository owner; do not post secrets in public Issues.

### License

No license file has been added yet. A public repository does not grant permission to freely copy, modify, or redistribute its code. A license can be added once the project owner selects one.

### Project layout

```text
Sources/
├── App/          app entry point and root view
├── Core/         models, discovery, transport, security, and storage
├── Drivers/      Android TV, LG webOS, Samsung Tizen, and DLNA
└── Features/     devices, pairing, remote, text input, voice, and diagnostics
Tests/            protocol, pairing, security, and remote unit tests
```
