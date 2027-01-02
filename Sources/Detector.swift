import Foundation

/// The only two languages supported by the first version.
enum LayoutLanguage: String {
    case russian
    case english

    var other: LayoutLanguage {
        self == .russian ? .english : .russian
    }
}

/// A fixed statistical language model, loaded exclusively from bundled data.
/// Words and n-gram tables contain no user text. See LanguageModel/ATTRIBUTION.txt.
private struct LanguageModel {
    let words: Set<String>
    let frequentWords: Set<String>
    let prefixes: Set<String>
    let sortedWords: [String]
    let counts: [String: Double]
    let total: Double
    let alphabet: [Character]

    init?(directory: URL, language: LayoutLanguage) {
        let code = language == .english ? "en" : "ru"
        guard let lexicon = try? String(contentsOf: directory.appendingPathComponent("\(code)-words.tsv"), encoding: .utf8),
              let ngrams = try? String(contentsOf: directory.appendingPathComponent("\(code)-ngrams.tsv"), encoding: .utf8) else { return nil }

        var ranked: [String] = []
        for line in lexicon.split(separator: "\n") {
            let columns = line.split(separator: "\t")
            if columns.count == 2, Int(columns[1]) != nil { ranked.append(String(columns[0])) }
        }
        var table: [String: Double] = [:]
        for line in ngrams.split(separator: "\n") {
            let columns = line.split(separator: "\t")
            if columns.count == 2, let count = Double(columns[1]), count > 0 { table[String(columns[0])] = count }
        }
        // Reject incomplete resources instead of accepting an accidental tiny model.
        guard ranked.count > 40_000, table.count > 30_000 else { return nil }
        let common = ranked.prefix(20_000)
        var starts = Set<String>()
        for word in common {
            var prefix = ""
            for char in word {
                prefix.append(char)
                if prefix.count >= 3 { starts.insert(prefix) }
            }
        }
        words = Set(ranked)
        frequentWords = Set(common)
        prefixes = starts
        sortedWords = ranked.sorted()
        counts = table
        total = table.reduce(0.0) { result, entry in
            entry.key.count == 1 && entry.key != "^" ? result + entry.value : result
        }
        alphabet = Array(language == .english ? "abcdefghijklmnopqrstuvwxyz" : "абвгдеёжзийклмнопрстуфхцчшщъыьэюя")
    }

    func containsPrefix(_ prefix: String) -> Bool {
        var low = 0
        var high = sortedWords.count
        while low < high {
            let mid = low + (high - low) / 2
            if sortedWords[mid] < prefix { low = mid + 1 } else { high = mid }
        }
        return low < sortedWords.count && sortedWords[low].hasPrefix(prefix)
    }

    /// Mean negative log2 likelihood per symbol. A interpolated conditional
    /// 1–4 character model uses backoff to avoid treating one new spelling
    /// error as impossible. Word boundary is only included after a delimiter.
    func loss(_ word: String, boundary: Bool) -> Double {
        let chars = Array("^" + word + (boundary ? "$" : ""))
        guard chars.count > 1 else { return 20 }
        let alpha = 3_500.0
        var sum = 0.0
        for i in 1..<chars.count {
            let current = String(chars[i])
            var probability = ((counts[current] ?? 0) + 1) / (total + 40)
            for k in 1...min(3, i) {
                let context = String(chars[(i - k)..<i])
                probability = ((counts[context + current] ?? 0) + alpha * probability) /
                    ((counts[context] ?? 0) + alpha)
            }
            sum -= log2(max(probability, 0.00001))
        }
        return sum / Double(chars.count - 1)
    }

    /// Edit-distance-one evidence, used solely for language confidence;
    /// nothing here suggests/returns a corrected word. Includes dropped,
    /// inserted, substituted and transposed letters.
    func nearFrequent(_ word: String, prefix: Bool, additional: Set<String> = []) -> Bool {
        let candidates = prefix ? prefixes : frequentWords
        func contains(_ candidate: String) -> Bool {
            candidates.contains(candidate) || additional.contains(candidate)
        }
        if contains(word) { return true }
        let original = Array(word)
        guard (4...18).contains(original.count) else { return false }
        for i in original.indices {
            var copy = original
            copy.remove(at: i)
            if contains(String(copy)) { return true }
            if i + 1 < original.count {
                copy = original
                copy.swapAt(i, i + 1)
                if contains(String(copy)) { return true }
            }
            copy = original
            for letter in alphabet where letter != original[i] {
                copy[i] = letter
                if contains(String(copy)) { return true }
            }
        }
        for i in 0...original.count {
            var copy = original
            copy.insert(alphabet[0], at: i)
            for letter in alphabet {
                copy[i] = letter
                if contains(String(copy)) { return true }
            }
        }
        return false
    }
}

/// Conservative, offline recognition of layout errors. The caller must have
/// mapped the physical keys and confirmed a safe, editable field/context.
/// The detector does not observe, log, store or send user input.
struct LayoutDetector {
    typealias WordRecognizer = (String, LayoutLanguage) -> Bool?
    private let knownWord: WordRecognizer?
    private let englishModel: LanguageModel?
    private let russianModel: LanguageModel?
    private let shortEnglish: [String: Int]
    private let shortRussian: [String: Int]

    /// Independent corpus from wordfreq (2–5 letters); scores are Zipf*100.
    /// Supplementary evidence only, not a replacement of the original model.
    private static func shortScores(_ directory: URL?, code: String) -> [String: Int] {
        guard let directory,
              let text = try? String(contentsOf: directory.appendingPathComponent("\(code)-short-frequencies.tsv"), encoding: .utf8) else { return [:] }
        var result: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let columns = line.split(separator: "\t")
            guard columns.count == 2, (2...5).contains(columns[0].count),
                  let score = Int(columns[1]), (100...900).contains(score) else { continue }
            result[String(columns[0])] = score
        }
        return result.count >= 1_000 ? result : [:]
    }

    private func shortScore(_ word: String, language: LayoutLanguage) -> Int {
        (language == .english ? shortEnglish : shortRussian)[word] ?? 0
    }

    var hasStatisticalModel: Bool { englishModel != nil && russianModel != nil }

    init(knownWord: WordRecognizer? = nil, modelDirectory: URL? = nil) {
        self.knownWord = knownWord
        let directory = modelDirectory ?? Bundle.main.resourceURL?.appendingPathComponent("LanguageModel", isDirectory: true)
        shortEnglish = Self.shortScores(directory, code: "en")
        shortRussian = Self.shortScores(directory, code: "ru")
        let en = directory.flatMap { LanguageModel(directory: $0, language: .english) }
        let ru = directory.flatMap { LanguageModel(directory: $0, language: .russian) }
        // Both models are required for comparable scores.
        englishModel = ru == nil ? nil : en
        russianModel = en == nil ? nil : ru
        _ = Self.englishWords
        _ = Self.russianWords
        _ = Self.englishProtected
        _ = Self.russianProtected
        _ = Self.fileAndDomainSuffixes
        _ = Self.chatRussian
        _ = Self.chatEnglish
    }

    private func model(for language: LayoutLanguage) -> LanguageModel? {
        language == .english ? englishModel : russianModel
    }

    private func candidates(original: String, converted: String, from: LayoutLanguage, minimum: Int) -> (String, String)? {
        guard (minimum...32).contains(original.count),
              original.count == converted.count,
              sourceShapeMatches(original, language: from),
              alphabetMatches(converted, language: from.other),
              safeCase(original), safeCase(converted) else { return nil }
        let source = original.lowercased()
        let target = converted.lowercased()
        guard source != target else { return nil }
        return (source, target)
    }

    private func protected(_ word: String, language: LayoutLanguage) -> Bool {
        Self.vocabulary(for: language).contains(word) ||
            Self.protectedTokens(for: language).contains(word) ||
            Self.chatWords(for: language).contains(word) ||
            model(for: language)?.words.contains(word) == true
    }

    /// Strong confidence only, before the user has completed a word. Never
    /// calls the system spell service: the event tap must stay responsive.
    func shouldConvertEarly(original: String, converted: String, from: LayoutLanguage) -> Bool {
        guard let (source, target) = candidates(original: original, converted: converted, from: from, minimum: 4),
              let src = model(for: from), let dst = model(for: from.other),
              !protected(source, language: from), !src.containsPrefix(source) else { return false }

        // A punctuation sequence might be code/an address whose remaining
        // characters have not been typed yet. Defer unless very strong natural
        // language evidence appears at the word boundary.
        if from == .english && source.contains(where: { "[];',.`".contains($0) }) {
            return false
        }
        if Self.structuredTargets.contains(target) { return false }
        let sourceLoss = src.loss(source, boundary: false)
        let targetLoss = dst.loss(target, boundary: false)
        let margin = sourceLoss - targetLoss

        if dst.prefixes.contains(target) || Self.vocabulary(for: from.other).contains(target) {
            // An unmistakably unnatural source and a frequent valid prefix.
            return sourceLoss >= 5.65 && targetLoss <= 4.25 && margin >= 2.85
        }
        // Permit a single typo when local n-gram evidence is overwhelming.
        // Check the statistical thresholds *before* the edit-distance search.
        guard sourceLoss >= 6.5, targetLoss <= 4.15, margin >= 3.6 else { return false }
        if dst.nearFrequent(target, prefix: true, additional: Self.vocabulary(for: from.other)) { return true }
        // For unseen long words, a large n-gram gap alone can be decisive.
        return source.count >= 7 && sourceLoss >= 8.0 && targetLoss <= 3.45 && margin >= 4.75
    }

    /// An omnibox may contain a URL, identifier or natural-language query.
    /// Use the early detector only for an alphabetic, confidently wrong
    /// prefix that actually exists in the target vocabulary, not a typo
    /// neighbor or a statistical-only guess. Never act on URL punctuation.
    func shouldConvertEarlyInAddress(original: String, converted: String, from: LayoutLanguage) -> Bool {
        guard let (source, target) = candidates(original: original, converted: converted, from: from, minimum: 4),
              alphabetMatches(source, language: from),
              let src = model(for: from), let dst = model(for: from.other),
              !protected(source, language: from), !src.containsPrefix(source),
              !Self.structuredTargets.contains(target) else { return false }
        let vocabulary = Self.vocabulary(for: from.other)
        // Compounds such as dogsitter may not occur in the bundled lexicon.
        // Require two independently plausible parts, rather than a blind
        // guess from n-grams; this also permits recognition after a very fast
        // typist has already passed the first recognizable prefix.
        let compound: Bool = {
            guard target.count >= 6 else { return false }
            for length in 3...(target.count - 3) {
                let left = String(target.prefix(length)), right = String(target.dropFirst(length))
                if (dst.frequentWords.contains(left) || vocabulary.contains(left)),
                   dst.containsPrefix(right) || vocabulary.contains(right) { return true }
            }
            return false
        }()
        guard dst.containsPrefix(target) || vocabulary.contains(target) || compound else { return false }
        let sourceLoss = src.loss(source, boundary: false)
        let targetLoss = dst.loss(target, boundary: false)
        return sourceLoss >= 6.5 && targetLoss <= 4.25 && sourceLoss - targetLoss >= 3.5
    }

    // Explicit conversational vocabulary, independently curated. Frequency
    // corpus and slang lexicon are separate: slang is not a spelling transform.
    private static let shortRussianWords = words("но не на по за из от до об во со бы ли же мы вы он ей им их ты то да ну уж ой ах ок ха хз пж чё че шо ор эх оп ко ни те го")
    private static let shortEnglishWords = words("am an as at be by do go he if in is it me my no of on or so to up us we ok hi yo oh ah ha eh ow um uh aw")
    private static let chatRussian = words("""
        ок лол фак шо ну да нет не но ага угу ого ой ах ха хз пж плз спс сори сорян чел чё че кек рофл жиза крч норм имхо ор жесть окей лан бро брат блин капец ахаха офк пасиб сенк хай хей пока спок сорри пипец упс эх оп вау офиг го изи гг рил мем топ нуб чил чилл жоска жиза жиз фейл бан ап пруф респект спасиб пасиба споки збс ништяк ничо ничё кароч оки лады окок кста схз тчк щас счас ща тя мя те чо шо дичь трэш треш жоско жиза сорь сорян пож плес плеск лмао хаха хех хых пхах ахах имхо кекв лул фуф фу фух
        """)
    private static let chatEnglish = words("""
        ok lol lmao rofl wtf fuck shit hi hey bye yes no yep nope nah bro dude thx ty pls plz btw idk omg brb gn gm gg np jk rip af rn fr tbh imo tf sus bruh cool nice wow yeah yo yup yikes oops yay aww welp meh ugh huh oof gosh dammit sorry thanks ofc wdym asap fyi ikr nvm dk iirc ttyl lmk smh istg ngl tbf tbh idc idgaf rn bff cya xoxo bc cuz cos sry soz srsly l8r yolo fam lit oki okie hehe haha heh kek noob ggwp ez wp gl hf gg cringe
        """)
    // Real abbreviations that are ambiguous regardless of the corpus.
    private static let additionalShortProtectedRU = words("тз тт пт пп кт тк ак рш жк жкх рф рб рк снг фсб ввс мвд мчс мск спб шт афк вгу")
    private static let additionalShortProtectedEN = words("jr sr lf yt id pc tv hr uk us eu ai ml pr pm am qa ux ui dc ac wc ult dj")
    private static func chatWords(for language: LayoutLanguage) -> Set<String> {
        language == .russian ? chatRussian : chatEnglish
    }
    private static func extraShortProtected(for language: LayoutLanguage) -> Set<String> {
        language == .russian ? additionalShortProtectedRU : additionalShortProtectedEN
    }

    /// A few explicit, case-sensitive chat-only collisions. Uppercase/title
    /// abbreviations remain intact; regular input/search/address fields keep
    /// even the lowercase abbreviation. No generic override for real words.
    private func chatCollision(_ original: String, target: String, from: LayoutLanguage) -> Bool {
        guard original == original.lowercased() else { return false }
        if from == .english {
            return ["jr":"ок", "lf":"да", "yt":"не"][original] == target
        }
        return original == "рш" && target == "hi"
    }

    private func shortConversationEvidence(source: String, target: String, from: LayoutLanguage) -> Bool {
        let length = source.count
        guard (2...5).contains(length),
              !Self.extraShortProtected(for: from).contains(source),
              shortScore(source, language: from) == 0 else { return false }
        let curated = Self.chatWords(for: from.other).contains(target)
        let functions = from.other == .russian ? Self.shortRussianWords : Self.shortEnglishWords
        // The curated chat lexicon deliberately includes absent slang. Only
        // use it when neither corpus nor known-word protection knows the source.
        if curated || (length == 2 && functions.contains(target)) { return true }
        // For other short words, require independent frequency evidence.
        // Avoid treating every possible two-letter code as natural language.
        if length <= 3, shortScore(target, language: from.other) >= (length == 2 ? 495 : 435),
           let src = model(for: from), let dst = model(for: from.other) {
            let sourceLoss = src.loss(source, boundary: true)
            let targetLoss = dst.loss(target, boundary: true)
            return shortScore(target, language: from.other) >= 575 ||
                    stronglyUnnatural(source, language: from) ||
                    (sourceLoss >= 4.25 && sourceLoss - targetLoss >= 0.7)
        }
        return false
    }

    private func shouldConvertShort(source: String, target: String, from: LayoutLanguage) -> Bool {
        let allowed = from.other == .russian ? Self.shortRussianWords : Self.shortEnglishWords
        guard allowed.contains(target), stronglyUnnatural(source, language: from),
              let src = model(for: from), let dst = model(for: from.other) else { return false }
        let sourceLoss = src.loss(source, boundary: true)
        let targetLoss = dst.loss(target, boundary: true)
        return sourceLoss >= 5.5 && targetLoss <= 4.8 && sourceLoss - targetLoss >= 2.5
    }

    /// More evidence is available at the word boundary. If statistical
    /// resources are missing, fall back to the original exact-word rule.
    func shouldConvert(original: String, converted: String, from: LayoutLanguage, conversational: Bool = false) -> Bool {
        guard let (source, target) = candidates(original: original, converted: converted, from: from, minimum: 2) else { return false }
        if Self.structuredTargets.contains(target) { return false }
        if conversational, hasStatisticalModel, chatCollision(original, target: target, from: from) { return true }
        if protected(source, language: from) || knownWord?(source, from) == true { return false }
        if source.count <= 3, Self.extraShortProtected(for: from).contains(source) { return false }

        // Do not broaden short-token switching inside address/search-like
        // fields using ambiguous chatter. The ordinary algorithm remains.
        if conversational, hasStatisticalModel, shortConversationEvidence(source: source, target: target, from: from) { return true }
        if source.count == 2 { return shouldConvertShort(source: source, target: target, from: from) }

        let targetKnown = Self.chatWords(for: from.other).contains(target) || Self.vocabulary(for: from.other).contains(target) ||
            model(for: from.other)?.words.contains(target) == true ||
            knownWord?(target, from.other) == true

        if source.count == 3 {
            return targetKnown && stronglyUnnatural(source, language: from)
        }
        guard let src = model(for: from), let dst = model(for: from.other) else { return targetKnown }

        let sourceLoss = src.loss(source, boundary: true)
        let targetLoss = dst.loss(target, boundary: true)
        let margin = sourceLoss - targetLoss
        if targetKnown {
            // A rare corpus token is weaker evidence than a frequent word.
            let frequent = dst.frequentWords.contains(target) || Self.vocabulary(for: from.other).contains(target)
            if frequent {
                return sourceLoss >= 4.35 && targetLoss <= 5.30 && margin >= 1.25
            }
            return sourceLoss >= 5.45 && targetLoss <= 4.65 && margin >= 2.0
        }
        // Unrecognized target: admit one typo only with demonstrably stronger
        // target-language n-grams and a frequent neighboring word. If source
        // itself looks like an ordinary one-letter typo, raise the bar sharply.
        guard sourceLoss >= 5.50, targetLoss <= 5.0, margin >= 1.5 else { return false }
        let typoEvidence = dst.nearFrequent(target, prefix: false, additional: Self.vocabulary(for: from.other))
        let strongUnseenWord = source.count >= 7 && sourceLoss >= 7.5 && targetLoss <= 3.5 && margin >= 4.5
        guard typoEvidence || strongUnseenWord else { return false }
        if src.nearFrequent(source, prefix: false, additional: Self.vocabulary(for: from)) {
            return sourceLoss >= 7.0 && margin >= 3.8 && targetLoss <= 4.15
        }
        return true
    }

    private static let structuredTargets = words("http https www localhost ftp sftp")
    private func sourceShapeMatches(_ string: String, language: LayoutLanguage) -> Bool {
        if alphabetMatches(string, language: language) { return true }
        // Russian letters х, ъ, ж, э, б, ю, ё share physical keys with
        // Latin punctuation. They are legitimate within a wrong-layout
        // Russian word, but URLs, contractions and obvious code are unsafe.
        guard language == .english,
              string.unicodeScalars.allSatisfy({ scalar in
                  (65...90).contains(scalar.value) ||
                  (97...122).contains(scalar.value) ||
                  "[];',.`".unicodeScalars.contains(scalar)
              }),
              string.unicodeScalars.contains(where: { (65...90).contains($0.value) || (97...122).contains($0.value) }) else { return false }

        let lower = string.lowercased()
        if lower.contains("[") && lower.contains("]") { return false }
        if lower.hasPrefix("www.") || lower.hasPrefix("http.") { return false }
        if Self.fileAndDomainSuffixes.contains(where: lower.hasSuffix) { return false }
        let pieces = lower.split(separator: ".", omittingEmptySubsequences: false)
        if pieces.count > 1 && pieces.allSatisfy({ Self.englishWords.contains(String($0)) ||
                                                   Self.englishProtected.contains(String($0)) }) { return false }
        return true
    }

    private func alphabetMatches(_ string: String, language: LayoutLanguage) -> Bool {
        !string.isEmpty && string.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            switch language {
            case .english:
                return (65...90).contains(value) || (97...122).contains(value)
            case .russian:
                return (0x0410...0x044F).contains(value) || value == 0x0401 || value == 0x0451
            }
        }
    }

    private func safeCase(_ string: String) -> Bool {
        if string == string.lowercased() { return true }
        // Title case is safe; an acronym (or an identifier like iPhone) is not.
        // Initial punctuation in the Latin layout can correspond to an upper-
        // case Cyrillic letter only if the mapping confirms it. Lowercase
        // input is already accepted above, and the target case is checked too.
        guard let initial = string.first, initial.isUppercase else { return false }
        return String(string.dropFirst()) == String(string.dropFirst()).lowercased()
    }

    private func stronglyUnnatural(_ lowercase: String, language: LayoutLanguage) -> Bool {
        switch language {
        case .english:
            // Ignore y for this narrow heuristic: "ytn"/"fyr" are typical
            // wrong-layout triples; recognizable English tokens are excluded above.
            return lowercase.contains(where: { "[];',.`".contains($0) }) ||
                   !lowercase.contains { "aeiou".contains($0) }
        case .russian:
            if !lowercase.contains(where: { "аеёиоуыэюя".contains($0) }) { return true }
            // These characters at the beginning or particular adjacent
            // consonants are unusually unlikely in a 3-letter Russian word.
            if let initial = lowercase.first, "ъьы".contains(initial) { return true }
            if ["щщ", "йй", "ъъ", "ьь", "жж", "цц", "чч", "ыы", "дщ",
                "щд", "йщ", "щй", "жщ", "щж", "ъь", "ьъ"].contains(where: lowercase.contains) {
                return true
            }
            return false
        }
    }

    private static func vocabulary(for language: LayoutLanguage) -> Set<String> {
        language == .russian ? russianWords : englishWords
    }

    private static func protectedTokens(for language: LayoutLanguage) -> Set<String> {
        language == .russian ? russianProtected : englishProtected
    }

    private static func words(_ string: String) -> Set<String> {
        Set(string.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    // Original, deliberately small seed vocabularies covering everyday
    // communication. They are not full dictionaries or spelling autocorrect.
    private static let russianWords = words("""
        привет приветы здравствуйте здравствуй доброе добрый добрая хорошие хороший хорошая
        хорошо отлично замечательно прекрасно чудесно нормально понятно ясно верно точно
        интересно удобно вкусно быстро медленно спокойно громко тихо легко сложно просто
        конечно спасибо благодарю пожалуйста извините извини простите прости пока прощай
        добро пожаловать рад рада рады удачи счастливо приятно приятно познакомиться
        меня тебя себя нами вами вами ними ему ею её его ему им ими нам вам нас вас них него неё
        менялись меняется меняю зовут зовёт зовет звать зовём зовем зовёшь зовешь
        имя имени именем фамилия фамилии отчество представиться представился представилась
        живу живёт живет живёшь живешь жили живём живем жить учусь учится учиться учился училась
        был бы была бы было бы будем будете будешь будут будьте получаю получаем получаете
        сделано готово готов готова готовы дела делом делами радостно рады правильно неправильно
        русский английский русскими английскими набирать набрал набрала набираю набор печатать
        печатаю печатаешь печатает печатал печатала переключается переключаю переключил переключила
        проверяем проверяешь работает повторно повторить повторяю повторил появилось появляется
        пользовательские настройки проверяется исправляется исправляет вышло вышел вышла
        люблю любишь любит любить хотелось хотели приятно понравилось нравится подскажи
        покажи покажем показал показала отвечаю ответил ответила ответить спрашиваю спросил
        думаю думаешь думал думала думать уверен уверена уверены считаю считать посчитал
        встретить встретил встречаю знакомый знакомая знакомые знакомиться знакомлюсь
        рассказываю расскажет рассказал рассказывает общаюсь общаться разговор поговорить
        пишем пишете пишешь пишут читаешь читаете читают смотрим смотрите смотрят
        учим учите учат знаем знаете знают найдём найдем найдёте найдете найду найдут
        понимаю понимаем понимаете понимают помню помнишь помнит вспомнить вспоминаю
        сколько такой какая такие столько тотчас совсем наверняка обязательно действительно
        как какой какая какое какие когда куда где зачем почему чтобы потому поэтому
        что кто кого кому кем чем чей чья чьё чьи если иначе вдруг потом тогда сейчас
        сегодня вчера завтра утром вечером ночью днём днем всегда иногда никогда
        уже ещё еще снова опять сразу почти совсем очень слишком больше меньше
        здесь там туда сюда рядом везде нигде откуда далеко близко вперед назад вместе
        каждый каждая всё все всего всех все-таки весь вся каждого каждой любой любая
        любое свой своя свои моя моё мое мои твой твоя твоё твое твои наш наша наше наши
        ваш ваша ваше ваши этот эта это эти тот та то те такой такая такое такие
        так нет ага угу ладно давай давайте можно нельзя надо нужно нужен нужна нужны
        хочу хочешь хочет хотим хотите могут могу можешь может можем можете будут будет
        был была было были буду есть стал стала стали значит наверное наверно возможно
        понимаю понимаешь понимает понял поняла понять знаешь знаю знает узнать
        видел видела видеть вижу слышу слышишь слушаю говорить сказал сказала сказать
        написал написала пишу писать напиши прочитать читать читаю смотрю смотри смотреть
        делать делаю делает сделать сделал сделала работаю работать работает работал
        проверил проверила проверить проверка проверь проверяю работает заработало
        решать решил решено решение задача задачи вопрос вопросы ответ ответы вариант
        варианты пример примеры смысл результат план проект проекты программа программы
        приложение приложения система системы версия версии настройка настройки настроить
        включить включено выключить выключено отключить отключено переключить переключение
        переключатель раскладка раскладки клавиатура клавиатуры клавиша клавиши слово слова
        текст текста написать ошибка ошибки исправить исправлено исправление исправления
        русский русская русские русское английский английская английские английское язык
        языки языков символ символы буква буквы пробел пробелом пробелы автоматически
        автоматический автоматическая автоматическое вручную правильный правильно
        неправильный неправильно работа работы рабочий рабочая день дня дней неделя недели
        месяц месяца месяцев год года годов время времени минута минуты минут секунда секунд
        час часы часов сегодня завтрашний утро вечер ночь приветствую человек люди друг
        друзья подруга знакомый коллеги коллега команда командой директор руководитель
        менеджер сотрудник сотрудники персонал компания компании клиент клиенты партнёр
        партнер партнёры партнеры рынок продукт продукты продажа продажи деньги стоимость
        цена цены оплата оплатить платёж платеж готов готова готовы готово подготовить
        подготовил создать создал создала тест тесты протестировать обновить обновление
        загрузить скачать установить установка установлен удаление удалить открыть открыто
        закрыть закрыто запуск запустить запущено остановить остановлено остановка начать
        начинаем продолжить продолжим продолжение закончить завершить завершено
        завершение сохранить сохранять сохранено сохранение файл файлы папка папки документ
        документы данные таблица таблицы список списки отчёт отчет отчёты отчеты письмо
        письма сообщение сообщения написать отправить отправил отправлено получить
        получил получено ответить ответил адрес адреса контакт контакты почта ссылка ссылки
        сайт сайты браузер окно окна экран интерфейс меню кнопка кнопки функция функции
        приложение телефон компьютер ноутбук клавиатура мышь курсор ввод вывод память
        история сервер интернет сеть пароль безопасность разрешение доступ доступы
        приватность отключение подключение подключить включение обновление разработка
        разработчик код кодом алгоритм словарь тестирование стабильный стабильная
        стабильность проверено работает рабочая работаешь работаем ситуация ситуациям
        пользователь пользователи пользуюсь удобство удобно любимый обычный новый новая
        новое новые старый старая старое старые первый первая первое второй вторая третья
        следующий следующая следующее последний последняя последнее финальный финальная
        финальное большой большая большое маленький маленькая маленькое хороший плохой
        плохая важный важная важное главное важнее полный полная полностью частично
        часть части целиком только ещё иначе отдельно общий общая общие основа основные
        часть порядок один одна одно два две три четыре пять шесть семь восемь девять
        десять сто тысяча много мало несколько сколько столько примерно около точно
        хочу хотим попробуй попробуем попробовать получается получится получилось
        пришли пришёл пришел пришла пришло отправлю пришлю создам сделаю проверю скажу
        показать покажи посмотреть посмотри поиск найти найди нашёл нашел нашла нашлось
        изучить изучил изучила изучение выбрать выбрал выбрала выбирать выбор лучше лучший
        худший хуже оценить оценка мнение совет посоветуй предложение предложи вариант
        составить составил составила состав отчётность отчетность сообщение написать
        расскажи рассказать объясни объяснить помоги помочь помощь поддержка поддержать
        встреча встречи договор договоры договорились согласен согласна согласовано
        изменить изменил изменения исправил исправила замена заменить поменять поменял
        покупать купить покупка платный платная платное бесплатный бесплатная бесплатное
        машина машины дом дома квартира квартиры город города страна страны путешествие
        еда вода кофе чай завтрак обед ужин ресторан магазин дорога билет билеты поезд
        самолёт самолет погода солнце снег дождь холод тепло жарко приятно горячий
        музыка фильм фильмы книга книги игра игры играть играл играть телефон фото
        фотография видео картинка изображение цвет цвета белый чёрный черный красный
        зелёный зеленый синий жёлтый желтый свет светлый тёмный темный прозрачный
        размер вес рост спорт тренировка здоровье отлично устал отдых отдыхать отпуск
        люблю любишь любим нравится нравится счастье жизнь живу живёт живет жить
        будь будьте всего хорошего всем доброго всем привет жду ждём ждем ожидаю
        ожидание скоро долго минутку секунду подожди подождать успеть вовремя
        кажется думаю думал думала понимаю понял поняла считаю уверен уверена
        обязательно необходимо достаточно важно желательно спасибо добрый вечер
        мир мот чудо труд трудный лето осень зима весна земля небо море река озеро
        семь семьёй семьей семья отец мама мать папа брат сестра родители ребёнок ребенок
        завтракаю здорово вечерний утренний стоп старт стартовать стопор проблема
        гарантии качество исправление порядок выяснить уточнить уточни данные информация
        русский английский россия казахстан алматы москва ростов европа github
        """)

    private static let englishWords = words("""
        hello hi hey welcome goodbye thanks thank please sorry excuse yes nope okay ok
        good morning evening night afternoon great excellent perfect nice wonderful
        amazing awesome fine well bad better best easy difficult hard simple interesting
        convenient quick quickly slowly fast right wrong correct incorrect ready done
        what which when where why who whom whose how because therefore although though
        if unless while before after then now today tomorrow yesterday tonight later soon
        always sometimes never already still again immediately almost very really too
        here there away near far everywhere nowhere together apart forward back
        each every any some all none both either neither one two three four five six seven
        eight nine ten hundred thousand many few more less much enough several many
        this that these those the an and are not can could will would should may might
        must have has had do does did doing done was were been being become became
        is it its my your his her our their own other another same different new old
        first second third last next final current previous following latest complete
        incomplete full partial common normal special important main major minor simple
        small large big little long short high low true false black white green red blue
        yellow light dark clear transparent color colors size weight height
        know knows knew known think thinks thought understand understood mean means
        meaning see saw seen look looks looking watch watched listen hear heard
        want wants wanted need needs needed try tried trying work works worked working
        make makes made making build built building create created creating open opened
        opening close closed closing start started starting stop stopped stopping
        finish finished finishing end ended ending save saved saving delete deleted
        deleting remove removed removing add added adding update updated updating
        change changed changing switch switched switching select selected selecting
        enable enabled enabling disable disabled disabling install installed installing
        launch launched launching restart restarted run running test tests tested testing
        check checks checked checking verify verified verification fix fixed fixing
        write writes wrote written writing read reads reading type typed typing
        send sends sent sending receive received receiving answer answers answered
        reply replied request requested ask asked asking tell tells told telling
        show shows showed showing display displayed choose chose chosen choosing
        find finds found finding search searched searching download downloaded upload
        uploaded share shared sharing copy copied paste pasted move moved moving
        help helps helped helping support supported supporting use uses used using
        user users developer developers development project projects product products
        program programs app apps application applications system systems version versions
        release releases stable unstable feature features function functions settings
        preferences setting options configuration option menu menus button buttons keyboard
        keyboards layout layouts input inputs output outputs text texts word words
        language languages russian english character characters letter letters number
        numbers key keys space spaces symbol symbols code codes error errors correction
        corrections corrected automatic automatically manual manually shortcut shortcuts
        command commands control shift option select screen display cursor mouse computer
        laptop desktop phone device devices file files folder folders document documents
        data information list lists table tables report reports message messages
        email emails mail letter letters address addresses contact contacts link links
        page pages website websites web browser browsers internet network networks server
        servers memory history password passwords access security privacy permission
        permissions private public account accounts login logout log logs service
        services client clients customer customers company companies team teams coworker
        manager director employee employees person people man woman men women friend
        friends family mother father sister brother child children partner partners
        colleague colleagues group groups meeting meetings task tasks question questions
        idea ideas plan plans goal goals work working job jobs time times date dates
        minute minutes second seconds hour hours day days week weeks month months year
        years money payment payments cost costs price prices paid free subscription
        subscriptions buy buys bought buying sell sold sale sales market markets business
        customer customers owner owners review reviews feedback result results success
        failure failed issue issues problem problems solution solutions solve solved
        note notes detail details example examples exactly actually probably possible
        impossible certainly definitely maybe sure unsure likely unlikely why not
        nothing something everything anything someone everyone anyone nobody
        whoever whatever whenever wherever however somehow sorry please welcome
        love loves loved like likes liked life lives live living home house room rooms
        city cities country countries travel traveling trip trips journey vacation
        car cars bus train plane flight flights road roads airport station ticket tickets
        food water coffee tea breakfast lunch dinner restaurant shop store hotel
        weather sun snow rain hot cold warm cool wind spring summer autumn winter
        music song songs movie movies film films book books game games play playing
        picture pictures photo photos image images video videos design designs
        art artist style styles glass apple mac macos swift keyboard settings layout
        privacy rights legal license local global github server online offline
        windows linux chrome safari telegram notes terminal finder textedit
        world hello goodbye thanks welcome morning evening night good afternoon
        understand understand use correct choose select calculate enter username
        menu preferences application english russian forward backward reference
        standard custom secure protected safe dangerous fast slow quick test
        """)
    
    // Device/app names, common technical abbreviations, and familiar Latin or
    // Cyrillic identifiers should not be automatically interpreted as words in
    // another layout, including when the optional recognizer is available.
    private static let englishProtected = words("""
        api url uri http https www com net org io ru kz eu uk ftp ssh scp sftp
        npm npx git svn cli gui ui ux json yaml toml xml html css svg js jsx ts tsx
        php sql db dns ip tcp udp vpn ssl tls jwt oauth uuid guid crc md5 sha
        cpu gpu ram rom ssd hdd usb os sdk ide idev xcode regex utf ascii
        macos swift swiftui appkit carbon darwin github gitlab docker kubernetes
        react vue node python pip ruby java rust go cpp obj llvm bash zsh
        grep awk sed sudo chmod chown echo cat cd ls pwd mv rm cp mkdir
        abc qwe qwert qwerty asdf asdfgh asdfghjkl fghj hjkl jkl zxc zxcv zxcvb test admin root localhost
        youtube google gmail apple iphone ipad icloud telegram whatsapp zoom
        slack discord samsung android chrome safari firefox opera windows
        microsoft office word excel outlook powerpoint openai codex chatgpt
        gpt claude bmw mercedes audi toyota honda kia tesla nike
        brb ttyl lol omg btw fyi asap thx idk afaik iirc faq tbd
        don't doesn't didn't won't wouldn't can't cannot couldn't shouldn't isn't
        aren't wasn't weren't hasn't haven't hadn't it's that's what's who's
        where's there's here's let's i'm you're he's she's we're they're i've
        you've we've they've i'll you'll he'll she'll we'll they'll i'd you'd
        he'd she'd we'd they'd foo.bar console.log object.method
        """)
    private static let fileAndDomainSuffixes = words("""
        .com .net .org .io .ru .kz .eu .uk .dev .app .ai .edu .gov .info .me .co
        .txt .csv .pdf .doc .docx .ppt .pptx .xls .xlsx .pages .jpg .jpeg .png
        .gif .svg .mp3 .mp4 .mov .zip .dmg .pkg .swift .py .js .ts .css .html
        .json .yaml .yml .xml .php .sh .md .log .conf .ini
        """)
    private static let russianProtected = words("""
        йцукен фыва олдж ячсм рф сша ес рк фио ооо ао пао ип инн огрн ндс вич гпт айпи юсб
        руб тг тенге долл мск спб чп кв км см мм кг гб мб кб хз
        """)
}
