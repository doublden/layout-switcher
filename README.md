# Layout Switcher

[English](#english) · [Скачать для Mac с чипом Apple](https://github.com/doublden/layout-switcher/releases/tag/v0.3.1)

**Layout Switcher — бесплатный автоматический переключатель русской и английской раскладки для macOS.** Забыл поменять язык и набрал `ghbdtn`? Утилита распознаёт ошибочную раскладку и превращает набранное в `привет`, продолжая ввод на русском. В очевидных случаях переключение происходит ещё до конца слова.

Приложение живёт в строке меню, работает полностью локально и не требует подписки или аккаунта.

## Как установить

1. [Скачай Layout-Switcher-0.3.1-arm64.zip](https://github.com/doublden/layout-switcher/raw/v0.3.1/downloads/Layout-Switcher-0.3.1-arm64.zip). Нужен Mac с чипом Apple и macOS 26 или новее.
2. Распакуй ZIP, перетащи **Layout Switcher.app** в «Программы» и открой её.
3. Если macOS просит разрешения, нажми **«Нужны разрешения»** в панели. Предоставь только Layout Switcher «Универсальный доступ» (в macOS 27 — «Управление устройством и доступ к данным») и «Мониторинг ввода». В приложении есть кнопки для прямого перехода к каждой настройке. После выдачи нажми **«Проверить»**. При обновлении может потребоваться перепривязка записей разрешений или перезапуск.
4. Если нужна помощь, внизу страницы «Разрешения» нажми **«Попросить ИИ выдать разрешения»**, скопируй готовый промт и вставь его в ИИ-агента с управлением компьютером. Подтверждай системные запросы самостоятельно. Приложение не подключается к ИИ и не отправляет ему данные.

Сборка имеет локальную ad-hoc подпись и не нотарифицирована Apple. Если запуск блокируется, проверь источник и следуй [официальной инструкции Apple](https://support.apple.com/ru-ru/102445). Не отключай системную защиту.

## Как пользоваться

- Левый клик по значку ⇄ RU / EN открывает основное окно; правый клик или Control + клик — быстрое меню.
- **«Включить» / «Выключить»** управляет автоматикой; выбрать момент переключения можно в настройках «…».
- **Ctrl + Shift + Space** вручную конвертирует слово или отменяет последнее переключение в поддерживаемом поле. В настройках можно выбрать одиночный короткий Option (Alt).
- В настройках доступны русский/английский интерфейс, три оригинальных звука с предпрослушиванием, автозапуск и исключения слов и приложений. Звук можно отключить.
- Для проверки открой пустой документ TextEdit, набери `ghbdtn` в EN или физические клавиши `hello` в RU. Опечатки утилита не исправляет: `рудщ` может превратиться в `helo`, а не `hello`.

## Приватность и ограничения

Приложение не сохраняет историю набора, не отправляет текст наружу, не исправляет орфографию и не переводит слова. Анализ буквенных сочетаний выполняется на устройстве. Приватный набор звуков пользователя не распространяется.

**0.3.1 — короткие слова и разговорный язык.** Добавлены 18 167 частотных записей wordfreq для слов длиной 2–5 букв и словарь разговорных сокращений. Улучшено распознавание «ок», «лол», «фак», «шо», «там», «да», «не», «но», ok, hi, lol и других коротких слов на пробеле. В модельном тесте распознано 265 из 305 слов в неверной раскладке против 167 в предыдущей версии; в правильной раскладке 0 ложных переключений на этом наборе. Некоторые совпадающие сокращения остаются неоднозначными.

**0.3.0 — расширенная совместимость.** Переключение проверено в Comet (включая адресную строку), Chrome, Safari, TextEdit, Заметках и поле темы Mail. Улучшено раннее распознавание составных и коротких слов, исправлена контрастность главной кнопки в обеих темах macOS.

Автоматическая замена возможна только при безопасной проверке поля и курсора. Защищённые поля, неоднозначные сокращения, URL и приложения-исключения пропускаются. Очень быстрый набор, редкие слова, мессенджеры и тело письма Mail пока не гарантируются. Утилита предпочитает пропустить сомнительное слово, а не испортить текст.

## Разработка и лицензия

```bash
./scripts/test.sh
LAYOUT_SWITCHER_BUILD_APP="$PWD/.build/new-build/Layout Switcher.app" ./scripts/build.sh
```

Нативный Swift/AppKit/SwiftUI, без сетевых зависимостей при сборке и запуске. Код и оригинальные звуковые эффекты свободно распространяются по [MIT](LICENSE); данные языковой модели FrequencyWords / OPUS и wordfreq распространяются по CC BY-SA 4.0 ([атрибуция](Resources/LanguageModel/ATTRIBUTION.txt)).

© 2027 [doublden](https://github.com/doublden) · [Журнал версий](CHANGELOG.md)

---

## English

[Русский](#layout-switcher) · [Download for Apple silicon](https://github.com/doublden/layout-switcher/releases/tag/v0.3.1)

**Layout Switcher is a free automatic Russian–English keyboard layout switcher for macOS.** Forgot to change your input source and typed `ghbdtn`? The utility detects the wrong layout, converts it to `привет`, and continues typing in Russian. Confident matches can switch before you finish the word.

It lives in your menu bar, works entirely on-device, and requires no account or subscription.

### Install

1. [Download Layout-Switcher-0.3.1-arm64.zip](https://github.com/doublden/layout-switcher/raw/v0.3.1/downloads/Layout-Switcher-0.3.1-arm64.zip). Requires Apple silicon and macOS 26 or later.
2. Unzip, drag **Layout Switcher.app** to Applications, and open it.
3. Click **Permissions needed** (or «Нужны разрешения» if the interface is Russian). Grant Accessibility (called Device Management and Data Access on some macOS versions) and Input Monitoring only to Layout Switcher. The app provides direct links to the settings. Return and click **Check**. Updates may require refreshing the permission entries or restarting the app.
4. For assistance, click **Ask AI to grant permissions** at the bottom of Permissions, copy the prepared prompt into a computer-control AI agent, and approve system prompts yourself. Layout Switcher does not connect to an AI service or share your data.

The build is ad-hoc signed and not notarized by Apple. If macOS blocks startup, verify the download source and follow [Apple’s guide](https://support.apple.com/en-us/102445). Do not disable system protections.

### Use

- Click the ⇄ RU / EN menu bar icon for the main panel. Right-click or Control-click for quick actions.
- Select **Turn on / Turn off** to toggle automation. Use **… → Language → English** for the English interface; adjust switching timing in Settings.
- **Ctrl + Shift + Space** manually converts a word or undoes the last switch in supported fields. A brief single Option press can be selected instead.
- Settings include three original sound cues with preview and mute, launch at login, and word/app exceptions.
- Test in a blank TextEdit document: type `ghbdtn` with EN or the physical keys for `hello` with RU. Spelling is not corrected: `рудщ` may become `helo`, not `hello`.

### Privacy and limitations

No typing history, network transmission, spelling correction or translation. The letter-sequence model runs locally. The user's private sound pack is not distributed.

**0.3.1 — short words and conversational language.** Added 18,167 wordfreq frequency entries for 2–5-letter words and conversational abbreviations. Improved recognition of words such as ок, лол, фак, шо, там, да, не, но, ok, hi and lol at a space boundary. In a model test, 265 of 305 wrong-layout words were recognized vs. 167 previously, with zero false switches on correct-layout inputs in this test set. Some overlapping abbreviations remain ambiguous.

**0.3.0 — expanded compatibility.** Switching was verified in Comet (including the address bar), Chrome, Safari, TextEdit, Notes and the Mail subject field. Earlier detection of compound and short words and adaptive button contrast have been improved.

Automatic replacement requires safe verification of the field and caret. Secure fields, ambiguous abbreviations, URLs and excluded apps are skipped. Very fast typing, rare words, messaging apps and Mail message bodies are not guaranteed yet. The utility prefers skipping uncertain text over corrupting it.

### Build and license

Use the commands in the Russian section above. Native Swift/AppKit/SwiftUI with no network dependencies during build or runtime. Independently written code and original sound effects are distributed under [MIT](LICENSE); FrequencyWords / OPUS and wordfreq language-model data is distributed under CC BY-SA 4.0 ([attribution](Resources/LanguageModel/ATTRIBUTION.txt)).

© 2027 [doublden](https://github.com/doublden) · [Changelog](CHANGELOG.md)
