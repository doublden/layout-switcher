import Foundation

@main
struct DetectorTests {
    static func main() {
        let modelDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/LanguageModel", isDirectory: true)
        let detector = LayoutDetector(modelDirectory: modelDirectory)
        guard detector.hasStatisticalModel else {
            print("Bundled statistical language model missing or incomplete: \(modelDirectory.path)")
            exit(1)
        }
        var count = 0
        var failures: [String] = []
        
        struct Case {
            let original: String
            let converted: String
            let from: LayoutLanguage
            let expected: Bool
        }

        // Keyboard mapping fixture, independent from the app's TIS adapter.
        let latin = "qwertyuiop[]asdfghjkl;'zxcvbnm,.`"
        let cyrillic = "йцукенгшщзхъфывапролджэячсмитьбюё"
        let forward = Dictionary(uniqueKeysWithValues: zip(latin, cyrillic))
        let backward = Dictionary(uniqueKeysWithValues: zip(cyrillic, latin))
        func mistyped(_ intended: String, from: LayoutLanguage) -> String {
            let dictionary = from == .english ? backward : forward
            return String(intended.map { letter in
                let lower = Character(letter.lowercased())
                guard let translated = dictionary[lower] else { return letter }
                return letter.isUppercase ? Character(translated.uppercased()) : translated
            })
        }
        func run(_ test: Case, with checker: LayoutDetector = detector, early: Bool = false) {
            count += 1
            let result = early ? checker.shouldConvertEarly(original: test.original, converted: test.converted, from: test.from)
                : checker.shouldConvert(original: test.original, converted: test.converted, from: test.from)
            if result != test.expected {
                failures.append("\(early ? "early" : "boundary") \(test.from.rawValue): '\(test.original)' → '\(test.converted)' predicted \(result), expected \(test.expected)")
            }
        }

        for word in ["привет", "Привет", "спасибо", "меня", "зовут", "проверяем", "печатаю", "заработало", "раскладка", "программа",
                     "настройки", "работает", "автоматически", "добрый", "сегодня", "пока",
                     "как", "нет", "что", "так", "мир", "проверка", "русский"] {
            run(Case(original: mistyped(word, from: .english), converted: word, from: .english, expected: true))
        }
        for word in ["hello", "Hello", "thanks", "morning", "good", "keyboard", "language",
                     "welcome", "world", "setting", "switch", "test", "ready", "automatic"] {
            run(Case(original: mistyped(word, from: .russian), converted: word, from: .russian, expected: true))
        }
        for word in ["привет", "спасибо", "программа", "проверка", "русский", "раскладка"] {
            run(Case(original: word, converted: mistyped(word, from: .english), from: .russian, expected: false))
        }
        for word in ["hello", "thanks", "world", "keyboard", "language", "swift", "internet",
                     "git", "npm", "ssh", "qwerty", "admin", "api", "http", "url", "json",
                     "xyzzy", "codex", "test"] {
            run(Case(original: word, converted: mistyped(word, from: .russian), from: .english, expected: false))
        }
        for test in [
            Case(original: "yj", converted: "но", from: .english, expected: true),
            Case(original: "но", converted: "yj", from: .russian, expected: false),
            Case(original: "тщ", converted: "no", from: .russian, expected: true),
            Case(original: "no", converted: "тщ", from: .english, expected: false),
            Case(original: "YJ", converted: "НО", from: .english, expected: false),
            Case(original: "lf", converted: "да", from: .english, expected: false),
            Case(original: "GHBDTN", converted: "ПРИВЕТ", from: .english, expected: false),
            Case(original: "GhBdTn", converted: "ПрИвЕт", from: .english, expected: false),
            Case(original: "ghbдtn", converted: "привет", from: .english, expected: false),
            Case(original: "http://ghbdtn", converted: "йцукенгшщзхъ", from: .english, expected: false),
            Case(original: "ghbdtn.com", converted: "приветюсщь", from: .english, expected: false),
            Case(original: "foo_bar", converted: "ааааааа", from: .english, expected: false),
            Case(original: "ghbdtn1", converted: "привет1", from: .english, expected: false),
            Case(original: "ghbdtn!", converted: "привет!", from: .english, expected: false),
            Case(original: "ghbdtn", converted: "прив", from: .english, expected: false),
            Case(original: "hello", converted: "привет", from: .russian, expected: false),
            Case(original: "ghbdtn", converted: "цкенгщ", from: .english, expected: false),
            Case(original: "abc", converted: "как", from: .english, expected: false),
            Case(original: "dad", converted: "как", from: .english, expected: false),
            Case(original: "", converted: "", from: .english, expected: false)
        ] { run(test) }

        // Address/search bar: verify an actual partial word conversion without
        // a trailing space, and preserve valid Latin/Cyrillic names and URLs.
        func address(_ source: String, _ target: String, _ from: LayoutLanguage, _ expected: Bool) {
            count += 1
            let result = detector.shouldConvertEarlyInAddress(original: source, converted: target, from: from)
            if result != expected { failures.append("address \(source) → \(target): \(result), expected \(expected)") }
        }
        address(mistyped("dogs", from: .russian), "dogs", .russian, true)
        address(mistyped("dogsitter", from: .russian), "dogsitter", .russian, true)
        address(mistyped("привет", from: .english), "привет", .english, true)
        for word in ["dog", "dogs", "dogsitter", "google", "https", "www", "example.com", "ghbdtn.com", "my_file", "ghbdtn1", "yj"] {
            address(word, mistyped(word, from: .russian), .english, false)
        }
        for word in ["привет", "собака", "поиск", "яндекс", "москва", "но"] {
            address(word, mistyped(word, from: .english), .russian, false)
        }
        run(Case(original: "yj", converted: "но", from: .english, expected: false), early: true)

        // A recognizer can intentionally protect a valid original, but cannot
        // circumvent the field-independent safety filters. It may supply a
        // known candidate absent from the compact local vocabulary.
        let injected = LayoutDetector(knownWord: { word, language in
            if word == "ghbdtn", language == .english { return true }
            if word == "палеонтология", language == .russian { return true }
            return nil
        }, modelDirectory: modelDirectory)
        run(Case(original: "ghbdtn", converted: "привет", from: .english, expected: false), with: injected)
        run(Case(original: mistyped("палеонтология", from: .english), converted: "палеонтология", from: .english, expected: true), with: injected)
        
        // Version 0.2.0: no spelling correction; a misspelling is passed
        // through, in the intended layout, rather than replaced by a word.
        for word in ["helo", "helloo", "houre", "tomorow", "googel", "keybord", "langauge"] {
            run(Case(original: mistyped(word, from: .russian), converted: word, from: .russian, expected: true))
        }
        for word in ["приет", "привте", "првет", "спасбо", "работат", "клавиатра"] {
            run(Case(original: mistyped(word, from: .english), converted: word, from: .english, expected: true))
        }
        // Prefix switching must not cook the rest of a correctly typed word.
        for word in ["прив", "настр", "раск", "спас", "практ", "прове"] {
            run(Case(original: mistyped(word, from: .english), converted: word, from: .english, expected: true), early: true)
        }
        for word in ["hell", "helo", "good", "morn", "than", "lang", "keyboa"] {
            run(Case(original: mistyped(word, from: .russian), converted: word, from: .russian, expected: true), early: true)
        }
        // Ambiguous early forms should wait for more letters.
        run(Case(original: "луни", converted: "keyb", from: .russian, expected: false), early: true)
        // Long uncommon words outside the source vocabulary are recognized
        // by the character model, not by exact word matching.
        for word in ["нейролингвистический", "программируемость", "взаимозаменяемость", "переинициализированный", "рассинхронизация"] {
            run(Case(original: mistyped(word, from: .english), converted: word, from: .english, expected: true))
            run(Case(original: word, converted: mistyped(word, from: .english), from: .russian, expected: false))
        }
        for word in ["neurocomputational", "misconfiguration", "microarchitectural", "reinitializable", "hyperparameter"] {
            run(Case(original: mistyped(word, from: .russian), converted: word, from: .russian, expected: true))
            run(Case(original: word, converted: mistyped(word, from: .russian), from: .english, expected: false))
        }
        // These deliberately independent words and typos are typed correctly
        // (in the intended language); neither prefix nor full word should flip.
        let englishCorrect = ["beautiful", "restaurant", "sincerely", "extraordinary", "throughout", "bibliography", "quasar",
            "Alexandra", "McDonald", "keyboard", "technological", "electrolyte", "quantitative",
            "hleo", "helo", "hllo", "helol", "googel", "tomorow", "wierd", "brek", "definately",
            "seperately", "recieve", "wierdest", "trnaslate", "develpment", "githb", "pytho", "notebok",
            "qwerty", "asdf", "fghj", "http", "https", "localhost", "my_file", "a1b2c3", "example.com"]
        let russianCorrect = ["приветствие", "словарный", "транскрипция", "переосмысление", "кристаллизация", "психология",
            "Александра", "Кристина", "Казахстан", "Новосибирск", "электроэнергетика", "электролит",
            "првиет", "приет", "првет", "спасбо", "работат", "клавиатра", "пожалустa", "сегодя", "здравтсвуйте",
            "докумнеты", "разрабтка", "переклчение", "автамотически", "поробуй", "проверка", "йцукен", "фыва"]
        for (language, words) in [(LayoutLanguage.english, englishCorrect), (.russian, russianCorrect)] {
            for word in words {
                run(Case(original: word, converted: mistyped(word, from: language.other), from: language, expected: false))
                if word.count >= 4 {
                    for length in 4...word.count {
                        let prefix = String(word.prefix(length))
                        run(Case(original: prefix, converted: mistyped(prefix, from: language.other), from: language, expected: false), early: true)
                    }
                }
            }
        }
        // No early switching for short/ambiguous codes, structured strings or
        // title/acronym forms where a confident distinction cannot be made.
        for (source, target, language) in [
            ("ghb", "при", LayoutLanguage.english), ("lf", "да", .english),
            ("руд", "hel", .russian), ("qwerty", "йцукен", .english),
            ("ghbdtn1", "привет1", .english), ("foo.bar", "ащщюифк", .english),
            ("ghbдtn", "привет", .english), ("GHBDTN", "ПРИВЕТ", .english)
        ] {
            run(Case(original: source, converted: target, from: language, expected: false), early: true)
        }
        // Missing/broken resources retain the old conservative behavior, not a
        // half-trained statistical comparison.
        let fallback = LayoutDetector(modelDirectory: modelDirectory.appendingPathComponent("missing"))
        run(Case(original: "ghbdtn", converted: "привет", from: .english, expected: true), with: fallback)
        run(Case(original: "рудщ", converted: "helo", from: .russian, expected: false), with: fallback)
        run(Case(original: "ghbd", converted: "прив", from: .english, expected: false), with: fallback, early: true)

        // Deterministic synthetic typo benchmark. Select words at regular
        // intervals from different frequency ranks, then create NEW variants
        // (not the training strings) by deleting/substituting/transposing a
        // letter. Simulate online prefix decisions plus the final delimiter.
        // This is not a measurement on actual user typing or a held-out corpus.
        func sessionWouldSwitch(_ original: String, _ converted: String, from: LayoutLanguage) -> Bool {
            guard original.count == converted.count else { return false }
            if original.count >= 4 {
                for length in 4...original.count {
                    if detector.shouldConvertEarly(original: String(original.prefix(length)),
                                                   converted: String(converted.prefix(length)), from: from) { return true }
                }
            }
            return detector.shouldConvert(original: original, converted: converted, from: from)
        }
        var cleanTotal = 0
        var cleanFalse = 0
        var typoTotal = 0
        var typoFalse = 0
        var wrongTotal = 0
        var wrongDetected = 0
        var wrongTypoTotal = 0
        var wrongTypoDetected = 0
        for (language, code, alphabet) in [
            (LayoutLanguage.english, "en", Array("abcdefghijklmnopqrstuvwxyz")),
            (.russian, "ru", Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюя"))
        ] {
            let list = try! String(contentsOf: modelDirectory.appendingPathComponent("\(code)-words.tsv"), encoding: .utf8)
            let ranked = list.split(separator: "\n").compactMap { $0.split(separator: "\t").first.map(String.init) }
            let sourceWords = Set(ranked)
            for rank in stride(from: 250, to: min(ranked.count, 30_000), by: 97) {
                let word = ranked[rank]
                guard (5...16).contains(word.count) else { continue }
                let wrong = mistyped(word, from: language.other)
                cleanTotal += 1
                if sessionWouldSwitch(word, wrong, from: language) { cleanFalse += 1 }
                wrongTotal += 1
                if sessionWouldSwitch(wrong, word, from: language.other) { wrongDetected += 1 }
                let chars = Array(word)
                let index = 1 + rank % (chars.count - 2)
                var dropped = chars
                dropped.remove(at: index)
                var substituted = chars
                let replacementIndex = (rank * 7 + 11) % alphabet.count
                substituted[index] = alphabet[replacementIndex] == chars[index] ? alphabet[(replacementIndex + 1) % alphabet.count] : alphabet[replacementIndex]
                var transposed = chars
                transposed.swapAt(index, index + 1)
                for typo in Set([String(dropped), String(substituted), String(transposed)])
                    where typo != word && !sourceWords.contains(typo) {
                    let mapped = mistyped(typo, from: language.other)
                    typoTotal += 1
                    if sessionWouldSwitch(typo, mapped, from: language) { typoFalse += 1 }
                    wrongTypoTotal += 1
                    if sessionWouldSwitch(mapped, typo, from: language.other) { wrongTypoDetected += 1 }
                }
            }
        }
        print("Synthetic model benchmark: clean false switches \(cleanFalse)/\(cleanTotal); correct-layout typo false switches \(typoFalse)/\(typoTotal); incorrect-layout clean detected \(wrongDetected)/\(wrongTotal); incorrect-layout typos detected \(wrongTypoDetected)/\(wrongTypoTotal)")
        // Prevent regressions in conservative accuracy on this fixed sample,
        // while allowing incomplete recall rather than silently changing text.
        if cleanFalse > 0 || Double(typoFalse) > Double(typoTotal) * 0.01 {
            failures.append("Synthetic benchmark false-switch rate above 1%")
        }
        if failures.isEmpty {
            print("Detector tests passed: \(count)/\(count)")
        } else {
            print("Detector tests failed: \(failures.count)/\(count)")
            for failure in failures { print(failure) }
            exit(1)
        }
    }
}
