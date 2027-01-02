# Changelog / Журнал релизов

## 0.3.0 — 2027-01-02

- Переработана совместимость с браузерами и текстовыми полями: адресная строка Comet, поля страниц, редакторы и тема письма Mail.
- Улучшено распознавание составных и коротких слов, раннее переключение и безопасная проверка положения курсора.
- Исправлена контрастность основной кнопки в светлой и тёмной теме.
- 874/874 основных автоматических проверок, 468/468 проверок HTML-стенда. Независимый модельный корпус: 761/803 ошибочных раскладок распознано, 0/803 ложных переключений на правильной. Живые тесты браузеров и редакторов подтвердили работу с отдельными пропусками на быстром вводе.
- Ограничения: мессенджеры и тело письма Mail ещё не подтверждены; не все слова/поля поддерживаются. Сборка arm64 ad-hoc, без частных звуков.

### English

- Expanded compatibility with browser address bars, page inputs and native editors.
- Improved compound and short-word detection and safe verification before replacement.
- Adaptive light/dark button contrast.
- Automated tests and real typing scenarios passed with some misses under very fast typing; messaging apps and Mail body remain unverified.

## 0.2.3 — 2027-01-01 (beta)

- Free on-device RU/EN layout switching, early detection, undo and manual conversion.
- Bilingual UI, permission checks, app and word exceptions, three original sounds.
- Initial public beta. [Release](https://github.com/doublden/layout-switcher/releases/tag/v0.2.3).
