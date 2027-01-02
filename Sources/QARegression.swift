#if LAYOUT_SWITCHER_QA
import Foundation

/// Fixed, public-domain/original QA text. Nothing from the user's input or
/// files is incorporated. The ordinary app excludes this entire source.
struct QAParagraph {
    let intended: LayoutLanguage
    let start: LayoutLanguage
    let text: String
}

struct QARegression {
    let paragraphs: [QAParagraph]
    let interval: Int
    let boundaryPause: Int

    var expected: String { paragraphs.map(\.text).joined() }

    static func plan(_ name: String) -> QARegression? {
        // Carroll, Alice's Adventures in Wonderland (1865); Pushkin,
        // The Tale of the Fisherman and the Fish (1835), normalized to lower
        // case in the first pass. Added original prose supplies varied words.
        let en = "alice was beginning to get very tired of sitting by her sister on the bank and of having nothing to do. the morning was quiet and the little garden was full of sunlight. a dog ran through the open gate and stopped beside the wooden bench. the dogsitter listened to the birds and watched the clouds move slowly across the sky. no one hurried and everything seemed peaceful. "
        let ru = "жил старик со своею старухой у самого синего моря. они жили в ветхой землянке ровно тридцать лет и три года. море медленно шумело у берега и солнечный свет отражался в воде. знакомая тропинка вела к маленькому дому где на столе лежала открытая книга. но никто не торопился и спокойный день продолжался. "
        let mixed: [QAParagraph] = [
            QAParagraph(intended: .english, start: .russian, text: "hello my friend the quiet morning has arrived. "),
            QAParagraph(intended: .russian, start: .english, text: "привет сегодня мы проверяем работу программы. "),
            QAParagraph(intended: .english, start: .russian, text: "dogsitter keyboard language welcome tomorrow. "),
            QAParagraph(intended: .russian, start: .english, text: "спасибо но сейчас продолжаем печатать текст. "),
            QAParagraph(intended: .english, start: .russian, text: "helo no spelling correction please. "),
            QAParagraph(intended: .russian, start: .english, text: "приет и спасбо это проверка опечаток. ")
        ]
        // Each word is started on the deliberately incorrect layout, not just
        // the first word of a sentence. No Return, Tab or message-send action.
        func individual(_ words: String, language: LayoutLanguage, correct: Bool = false) -> [QAParagraph] {
            words.split(separator: " ").map { word in
                QAParagraph(intended: language, start: correct ? language : language.other, text: String(word) + " ")
            }
        }
        switch name {
        case "chat-short-ru":
            return QARegression(paragraphs: individual("ок лол фак шо там да не но ага угу ого хз пж спс чел чё кек рофл крч имхо норм бро хай пока", language: .russian), interval: 130, boundaryPause: 250)
        case "chat-short-en":
            return QARegression(paragraphs: individual("ok lol hi hey yes no bye yep bro wtf thx pls btw idk omg brb gm rip tbh imo sus cool wow yo", language: .english), interval: 130, boundaryPause: 250)
        case "chat-short-correct":
            return QARegression(paragraphs: individual("ок лол фак шо там да не но ага хз пж спс крч", language: .russian, correct: true) +
                individual("ok lol hi hey yes no bye bro wtf thx pls btw idk JR Jr LF", language: .english, correct: true), interval: 105, boundaryPause: 220)
        case "chat-short-phrase":
            return QARegression(paragraphs: [.init(intended: .russian, start: .english, text: "шо там ок лол фак да ага норм бро "),
                .init(intended: .english, start: .russian, text: "ok lol hey bro yep no thanks ")], interval: 85, boundaryPause: 220)

        case "long-en": return QARegression(paragraphs: [.init(intended: .english, start: .russian, text: en)], interval: 90, boundaryPause: 220)
        case "long-ru": return QARegression(paragraphs: [.init(intended: .russian, start: .english, text: ru)], interval: 90, boundaryPause: 220)
        case "long-mixed": return QARegression(paragraphs: mixed, interval: 100, boundaryPause: 240)
        case "fast-mixed": return QARegression(paragraphs: mixed, interval: 22, boundaryPause: 70)
        case "correct-en": return QARegression(paragraphs: [.init(intended: .english, start: .english, text: en)], interval: 45, boundaryPause: 100)
        case "correct-ru": return QARegression(paragraphs: [.init(intended: .russian, start: .russian, text: ru)], interval: 45, boundaryPause: 100)
        case "short-mixed": return QARegression(paragraphs: Array(mixed.prefix(2)), interval: 110, boundaryPause: 250)
        // Additional original prose, varying vocabulary, script changes and
        // the first word. Fixed scenarios only; no arbitrary keyboard input.
        case "travel": return QARegression(paragraphs: [
            .init(intended: .english, start: .russian, text: "travelers crossed the bridge and discovered a peaceful village beyond the mountains. "),
            .init(intended: .russian, start: .english, text: "путешественники остановились возле старого маяка и любовались морским пейзажем. ")
        ], interval: 100, boundaryPause: 250)
        case "technical": return QARegression(paragraphs: [
            .init(intended: .russian, start: .english, text: "инженер проверил соединения откалибровал датчики и подготовил оборудование. "),
            .init(intended: .english, start: .russian, text: "developers diagnosed unexpected errors and prepared a reliable configuration. ")
        ], interval: 100, boundaryPause: 230)
        case "everyday": return QARegression(paragraphs: [
            .init(intended: .english, start: .russian, text: "breakfast included sandwiches vegetables coffee and delicious chocolate cake. "),
            .init(intended: .russian, start: .english, text: "покупатель уточнил стоимость доставки и выбрал удобное время встречи. ")
        ], interval: 75, boundaryPause: 210)
        case "culture": return QARegression(paragraphs: [
            .init(intended: .russian, start: .english, text: "музыкант репетировал композицию и проверял звучание инструментов. "),
            .init(intended: .english, start: .russian, text: "photographers captured colorful portraits beside the illuminated fountain. ")
        ], interval: 90, boundaryPause: 230)
        case "typo": return QARegression(paragraphs: [
            .init(intended: .english, start: .russian, text: "restarant beatiful confguration tomorrow expresion. "),
            .init(intended: .russian, start: .english, text: "путешесвие докумнтация собеседвание настроика. ")
        ], interval: 105, boundaryPause: 250)
        case "correct-mixed": return QARegression(paragraphs: [
            .init(intended: .english, start: .english, text: "a curious student borrowed geography textbooks and summarized several chapters. "),
            .init(intended: .russian, start: .russian, text: "библиотекарь предложила прочитать биографию замечательного изобретателя. ")
        ], interval: 60, boundaryPause: 175)
        default: return nil
        }
    }
}
#endif
