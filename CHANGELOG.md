# Changelog / Журнал релизов

## 0.3.1 — 2027-01-02

- Расширены словари коротких слов и разговорных сокращений RU/EN: 18 167 дополнительных частотных записей wordfreq.
- Улучшено переключение для «ок», «лол», «фак», «шо», «там», «да», «не», «но», ok, lol, hi и других коротких слов.
- 1 545 автоматических проверок; 265/305 распознанных слов вместо 167/305, без ложных переключений на корректном тестовом наборе. Живой набор восьми контрольных русских слов в ChatGPT подтверждён владельцем; неоднозначные сокращения могут пропускаться или переключаться в многострочных полях.

### English

- Expanded RU/EN short-word and conversational abbreviation dictionaries with 18,167 additional wordfreq entries.
- Improved switching for common short phrases, slang and abbreviations.
- 1,545 automated checks passed; 265/305 wrong-layout words detected vs. 167/305 previously, with zero false switches on the correct-layout test set. The owner confirmed live typing of eight Russian test words in ChatGPT; some ambiguous abbreviations may still be skipped or switched in multiline fields.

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
