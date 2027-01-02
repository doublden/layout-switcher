import Foundation

@main
struct ShortWordsTests {
    static func main() {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/LanguageModel")
        let detector = LayoutDetector(modelDirectory: directory)
        guard detector.hasStatisticalModel else { fatalError("Missing models") }

        let latin = "qwertyuiop[]asdfghjkl;'zxcvbnm,.`"
        let cyrillic = "йцукенгшщзхъфывапролджэячсмитьбюё"
        let toRU = Dictionary(uniqueKeysWithValues: zip(latin, cyrillic))
        let toEN = Dictionary(uniqueKeysWithValues: zip(cyrillic, latin))
        func wrong(_ word: String, intended: LayoutLanguage) -> String {
            let map = intended == .russian ? toEN : toRU
            return String(word.map { map[$0] ?? $0 })
        }
        func detect(_ source: String, _ target: String, _ language: LayoutLanguage, chat: Bool = true) -> Bool {
            #if BASELINE
            return detector.shouldConvert(original: source, converted: target, from: language)
            #else
            return detector.shouldConvert(original: source, converted: target, from: language, conversational: chat)
            #endif
        }
        // Curated independently from the detector: short chat vocabulary and
        // everyday utterances, plus a separately sampled frequency-ranked corpus.
        let colloquialRU = "ок лол фак шо там да нет не но ну ага угу ого ой ах ха хз пж плз спс сори сорян чел чё че кек рофл жиза крч норм имхо ор жесть окей лан бро брат блин капец ахаха офк пасиб сенк хай хей пока привет спок сорри пипец упс эх оп вау офиг".split(separator:" ").map(String.init)
        let colloquialEN = "ok lol lmao rofl wtf fuck shit hi hey bye yes no yep nope nah bro dude thx ty pls plz btw idk omg brb gn gm gg np jk rip af rn fr tbh imo tf sus bruh cool nice wow yeah yo yup yikes oops yay aww welp meh ugh huh oof gosh dammit sorry thanks".split(separator:" ").map(String.init)
        func frequent(_ code: String) -> [String] {
            let file = directory.appendingPathComponent("\(code)-short-frequencies.tsv")
            let rows = (try! String(contentsOf: file, encoding: .utf8)).split(separator:"\n").compactMap { line -> (String,Int)? in
                let p = line.split(separator:"\t"); guard p.count == 2, let n = Int(p[1]), (2...3).contains(p[0].count) else { return nil }
                return (String(p[0]),n)
            }
            return rows.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.prefix(100).map(\.0)
        }
        var count = 0, failures: [String] = []
        var total = 0, hits = 0, falseSwitches = 0
        for (lang,names) in [(LayoutLanguage.russian,colloquialRU),(LayoutLanguage.english,colloquialEN)] {
            let all = Array(Set(names + frequent(lang == .english ? "en" : "ru"))).sorted()
            var missing: [String] = [], wrongCorrect: [String] = []
            var n = 0
            for expected in all {
                let typed = wrong(expected,intended:lang)
                guard typed != expected else { continue }
                if detect(typed,expected,lang.other) { n += 1 } else { missing.append(expected) }
                if detect(expected,typed,lang) { wrongCorrect.append(expected) }
            }
            let chatHits = names.filter { detect(wrong($0,intended:lang),$0,lang.other) }.count
            print("\(lang.rawValue): chat \(chatHits)/\(names.count), total \(n)/\(all.count); correct-layout switches \(wrongCorrect.count); misses=\(missing.joined(separator: ",")); correct-layout switches=\(wrongCorrect.joined(separator: ","))")
            total += all.count; hits += n; falseSwitches += wrongCorrect.count
        }
        print("Short corpus: \(hits)/\(total), correct-layout switches \(falseSwitches)/\(total)")
        #if !BASELINE
        func require(_ result: Bool, _ expected: Bool, _ message: String) {
            count += 1
            if result != expected { failures.append(message + " result=\(result) expected=\(expected)") }
        }
        // User-reported cases, plus short reactions and abbreviations without
        // a competing genuine word. All are tested in both intended scripts.
        let mandatoryRU = "ок лол фак шо там не но да ага угу ого ха хз пж плз спс сори сорян чел чё че кек рофл жиза крч норм имхо окей лан бро блин капец ахаха пасиб сенк хай хей".split(separator:" ").map(String.init)
        let mandatoryEN = "ok lol lmao rofl wtf fuck shit hi hey bye yes no yep nope nah bro dude thx pls plz btw idk omg brb gm rip tbh imo sus bruh cool nice wow yeah yo".split(separator:" ").map(String.init)
        for (language,words) in [(LayoutLanguage.russian,mandatoryRU),(LayoutLanguage.english,mandatoryEN)] {
            for expected in words {
                let mistyped=wrong(expected,intended:language)
                require(detect(mistyped,expected,language.other),true,"Wrong layout \(mistyped) -> \(expected)")
                require(detect(expected,mistyped,language),false,"Already correct \(expected)")
                if expected.count <= 3 { require(detector.shouldConvertEarly(original:mistyped,converted:expected,from:language.other),false,"Premature short switch \(mistyped)") }
            }
        }
        require(detect("jr","ок",.english,chat:false),false,"jr outside multiline")
        require(detect("Jr","Ок",.english),false,"Jr proper abbreviation")
        require(detect("JR","ОК",.english),false,"JR uppercase")
        require(detect("lf","да",.english,chat:false),false,"lf outside multiline")
        require(detect("ye","ну",.english),false,"ye legitimate English")
        require(detect("jar","офк",.english),false,"jar legitimate English")
        require(detect("тз","np",.russian),false,"Russian abbreviation")
        require(detect("пп","gg",.russian),false,"Russian abbreviation")
        require(detect("пт","gn",.russian),false,"Russian abbreviation")
        #endif
        if !failures.isEmpty { failures.forEach { print($0) }; exit(1) }
        print("Short-word assertions: \(count)/\(count)")
    }
}
