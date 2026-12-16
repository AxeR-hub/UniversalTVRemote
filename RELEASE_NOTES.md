# Universal TV Remote v1.0.0-beta.1

## Русский

Первая публичная beta для установки и проверки на реальных телевизорах. Приложение распространяется через GitHub для тестирования и не публикуется в App Store.

### Что включено

- Пульт для управления телевизором в локальной Wi-Fi сети.
- Навигация, центральная команда OK / Enter, основные системные и медиакоманды.
- Синхронизация набираемого на телефоне текста с активным полем телевизора.
- Голосовой ввод и фиксированное расположение интерфейса при открытой клавиатуре.
- Драйверы Android TV, LG webOS, Samsung Tizen и базовое управление совместимыми UPnP/DLNA устройствами.

### Проверенная совместимость

Вручную проверен только **Thomson на Android TV 9**, прошивка `V8-R41KT01-LF1V364.009097` (UnionTV). Совместимость с другими телевизорами и прошивками пока не подтверждена.

### Известные ограничения

- На проверенном Thomson кнопки настроек телевизора и выбора источника не открывают соответствующие меню.
- IPA в этом релизе не подписан Apple. Для установки его нужно подписать для своего устройства, например через AltStore или Sideloadly.
- XCTest и сборка в симуляторе не заменяют проверку на конкретной модели телевизора.

### Сборка

Для облачной сборки можно зарегистрироваться на [Codemagic](https://codemagic.io/). Новым аккаунтам может быть доступен пробный период или ограниченное бесплатное время сборки; условия зависят от аккаунта и тарифа.

SHA-256 приложенного IPA: `ea41ca7e61a014aaac9938f40f0135ec154cbac0d8ff4f3452804e1ea837e087`.

Чтобы сообщить об ошибке, создайте [Issue](https://github.com/AxeR-hub/UniversalTVRemote/issues) и укажите модель телефона, версию iOS, модель и прошивку телевизора, а также шаги воспроизведения. Не прикладывайте PIN-коды, токены или пароли.

---

## English

The first public beta for installing and testing the app with real TVs. This build is distributed on GitHub for testing and is not published to the App Store.

### What's included

- A remote for controlling TVs over a local Wi-Fi network.
- Navigation, center-button OK / Enter, and common system and media commands.
- Live synchronization of phone text with the active text field on the TV.
- Voice input and a remote layout that stays fixed while the keyboard is open.
- Drivers for Android TV, LG webOS, Samsung Tizen, and basic control of compatible UPnP/DLNA devices.

### Compatibility tested

Only a **Thomson TV running Android TV 9**, firmware `V8-R41KT01-LF1V364.009097` (UnionTV), has been tested manually. Compatibility with other TVs and firmware versions is not confirmed yet.

### Known limitations

- On the tested Thomson TV, the TV settings and input-source buttons do not open their menus.
- This IPA is not signed by Apple. Sign it for your own device with AltStore, Sideloadly, or a similar sideloading tool before installation.
- XCTest and simulator builds do not replace testing with a specific real TV model.

### Building

For cloud builds, you can sign up at [Codemagic](https://codemagic.io/). New accounts may receive a trial period or limited free build time; availability and terms depend on the account and current plan.

SHA-256 of the attached IPA: `ea41ca7e61a014aaac9938f40f0135ec154cbac0d8ff4f3452804e1ea837e087`.

To report a bug, create a [GitHub Issue](https://github.com/AxeR-hub/UniversalTVRemote/issues) with your phone model, iOS version, TV model and firmware, and steps to reproduce. Do not include PINs, tokens, or passwords.
