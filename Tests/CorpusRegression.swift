import Foundation

/// Independent, original QA prose. Tests the detector, not the OS event bridge.
/// Treat a miss as a measured limitation, not an instruction to rewrite text.
@main
struct CorpusRegression {
    static let english = """
    Yesterday the apartment caretaker found a cracked window beside the staircase. She contacted a technician who measured the frame and explained that the replacement glass would arrive sometime next Thursday.
    During a bicycle trip along the coast, travelers discovered a narrow path between the cliffs and stopped beside a lighthouse. A strong breeze carried the smell of salt and fresh seaweed across the harbor.
    Our project coordinator prepared an agenda for the workshop. Colleagues discussed milestones, estimates, deadlines, resources, invoices, unexpected delays, and a sensible method for distributing responsibilities among departments.
    The gardener planted rosemary, lavender, cucumber, tomatoes, strawberries, and several unfamiliar seedlings. By midsummer the greenhouse needed additional ventilation because the afternoon temperature rose unusually quickly.
    A museum curator carefully arranged ancient ceramics, bronze ornaments, handwritten manuscripts, and wooden instruments. Visitors admired the intricate patterns and wondered how people created such delicate objects without modern equipment.
    At the restaurant, friends ordered lentil soup, grilled vegetables, baked potatoes, mushroom risotto, sparkling water, and a slice of chocolate cheesecake. The conversation wandered from astronomy to architecture and music.
    An engineer examined the laboratory prototype, checked electrical connections, measured voltage, calibrated the sensors, and recorded the results. A colleague suggested simplifying the assembly procedure before manufacturing a larger batch.
    The apartment building has a comfortable elevator, a security gate, underground parking, and a spacious courtyard. Residents recently proposed installing better lighting, repairing damaged pavement, and planting trees near the entrance.
    A curious student borrowed geography textbooks and searched for information about ancient civilizations, migration, agriculture, and international trade. After reading several chapters, the student summarized the main facts in a notebook.
    While traveling through the mountains, hikers followed numbered signs, crossed a shallow stream, and reached a sheltered meadow. They unpacked sandwiches, adjusted their backpacks, and enjoyed the beautiful panorama before continuing.
    The librarian returned a collection of illustrated novels and recommended a biography about a remarkable inventor. Her favorite author described ordinary experiences with surprising humor and an unusually vivid imagination.
    A software developer diagnosed intermittent errors in an application, reviewed a configuration file, examined timestamps, and prepared a reliable automated test. The new implementation reduced unnecessary work without sacrificing accuracy.
    The customer asked whether the package contained replacement batteries, a charging cable, a protective cover, and an instruction booklet. Support confirmed the delivery date and explained how the warranty process works.
    A photographer adjusted the aperture and exposure before capturing the crowded marketplace. Warm sunlight reflected from colorful umbrellas, polished metal, woven baskets, and glass bottles.
    The committee considered practical alternatives for improving public transportation. Faster connections, accessible stations, affordable fares, and clear schedules could substantially improve everyday journeys for residents.
    An exhausted musician rehearsed a difficult arrangement, listened to a recording, and marked several passages requiring more attention. After a short break the performance sounded noticeably smoother.
    The carpenter sanded a rough wooden surface, tested the hinges, drilled small holes, and carefully tightened each screw. The finished cabinet looked simple, functional, and surprisingly elegant.
    Tomorrow a veterinarian will examine a playful puppy and explain routine care, exercise, grooming, vaccination, and nutrition. The animal seems unusually energetic and curious about every sound in the waiting room.
    Rain collected around the entrance, so the maintenance team inspected gutters, drainage channels, leaking pipes, and the roof. They scheduled repairs and carefully documented each problem before purchasing materials.
    A small publishing company designed a magazine featuring interviews, photographs, reviews, recipes, and essays. Editors checked punctuation, corrected factual errors, arranged illustrations, and discussed distribution.
    """
    static let russian = """
    Вчера управляющий домом обнаружил треснувшее окно рядом с лестницей. Мастер измерил раму и объяснил, что новое стекло доставят в следующий четверг. Пока помещение временно закрыли.
    Во время велосипедной прогулки путешественники заметили узкую тропинку между скалами и остановились возле маяка. Сильный ветер разносил запах моря и свежих водорослей над пристанью.
    Руководитель проекта подготовил повестку совещания. Коллеги обсуждали сроки, сметы, документацию, распределение обязанностей, закупку оборудования и возможную задержку поставок.
    Садовник высадил розмарин, лаванду, огурцы, помидоры, клубнику и несколько неизвестных растений. В середине лета теплица требовала дополнительного проветривания из-за высокой температуры.
    Сотрудник музея аккуратно расставил старинную керамику, бронзовые украшения, рукописи и деревянные инструменты. Посетители восхищались узорами и сложной техникой изготовления.
    В ресторане друзья заказали чечевичный суп, запечённые овощи, картофель, грибное ризотто, минеральную воду и шоколадный десерт. Разговор перешёл от астрономии к архитектуре и музыке.
    Инженер осмотрел лабораторный образец, проверил электрические соединения, измерил напряжение, откалибровал датчики и записал результаты. Коллега предложил упростить сборку перед изготовлением новой партии.
    В жилом комплексе есть просторный лифт, подземная парковка и уютный двор. Жители предложили установить дополнительное освещение, отремонтировать дорожное покрытие и посадить деревья возле входа.
    Любознательный студент взял учебники географии и искал информацию о древних цивилизациях, переселениях, земледелии и международной торговле. Основные сведения он законспектировал в тетради.
    Путешественники шли по указателям, перешли неглубокую речку и добрались до защищённой от ветра поляны. Они достали бутерброды, поправили рюкзаки и полюбовались великолепной панорамой.
    Библиотекарь вернула сборник иллюстрированных романов и посоветовала биографию замечательного изобретателя. Любимый писатель описывал обыкновенные события с удивительным юмором и живым воображением.
    Разработчик обнаружил периодические ошибки в приложении, проверил конфигурацию, изучил время выполнения и подготовил надёжный автоматический тест. Новая реализация уменьшила объём лишних операций.
    Покупатель уточнил, входят ли в комплект запасные батарейки, зарядный кабель, защитный чехол и инструкция. Сотрудник поддержки подтвердил дату доставки и объяснил порядок гарантийного обслуживания.
    Фотограф настроил диафрагму и выдержку перед съёмкой оживлённого рынка. Тёплый солнечный свет отражался от разноцветных зонтов, металлической посуды, плетёных корзин и стеклянных бутылок.
    Комиссия рассмотрела несколько вариантов развития общественного транспорта. Удобные пересадки, доступные станции, разумные тарифы и понятное расписание способны существенно улучшить ежедневные поездки.
    Уставший музыкант репетировал сложную аранжировку, прослушал запись и отметил фрагменты, требующие дополнительного внимания. После небольшого перерыва исполнение звучало заметно лучше.
    Плотник отшлифовал шероховатую поверхность, проверил петли, просверлил отверстия и осторожно затянул винты. Готовый шкаф выглядел простым, функциональным и неожиданно изящным.
    Завтра ветеринар осмотрит игривого щенка и объяснит правила обычного ухода, прогулок, расчёсывания и вакцинации. Животное чрезвычайно энергично и любопытно реагирует на каждый звук.
    Дождевая вода скопилась возле подъезда, поэтому обслуживающая организация обследовала водостоки, дренажные каналы, повреждённые трубы и крышу. Рабочие составили перечень материалов и назначили ремонт.
    Небольшое издательство оформило журнал с интервью, фотографиями, рецензиями, рецептами и очерками. Редакторы проверили пунктуацию, исправили фактические ошибки, распределили иллюстрации и обсудили тираж.
    """

    static func main() {
        let detector = LayoutDetector(modelDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/LanguageModel"))
        guard detector.hasStatisticalModel else { fatalError("Language model unavailable") }
        let en = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.`")
        let ru = Array("йцукенгшщзхъфывапролджэячсмитьбюё")
        let maps = [LayoutLanguage.english: Dictionary(uniqueKeysWithValues: zip(en,ru)), .russian: Dictionary(uniqueKeysWithValues: zip(ru,en))]
        let corpus: [(LayoutLanguage,String)] = [(.english, english), (.russian, russian)]
        var totalWords = 0, totalUnique = 0, totalDetected = 0, totalFalse = 0
        for (lang, prose) in corpus {
            let alphabet = Set(lang == .english ? "abcdefghijklmnopqrstuvwxyz" : "абвгдеёжзийклмнопрстуфхцчшщъыьэюя")
            let tokens = prose.lowercased().split(whereSeparator: { !alphabet.contains($0) }).map(String.init)
            let unique = Array(Set(tokens)).sorted()
            let map = maps[lang]!
            var hits = 0, early = 0, falseChanges = 0, shortMisses = 0, typoHits = 0, typoTotal = 0
            var misses: [String] = [], falseWords: [String] = []
            func mapped(_ word: String) -> String { String(word.map { map[$0] ?? $0 }) }
            func detected(_ a: String, _ b: String, _ from: LayoutLanguage) -> (Bool,Bool) {
                let prefix = (4...max(4,a.count)).contains { len in
                    len <= a.count && detector.shouldConvertEarly(original: String(a.prefix(len)), converted: String(b.prefix(len)), from: from)
                }
                return (prefix || detector.shouldConvert(original: a, converted: b, from: from), prefix)
            }
            for word in unique {
                let wrong = mapped(word)
                let (hit, prefix) = detected(wrong,word,lang.other)
                if hit { hits += 1 } else { misses.append(word); if word.count <= 3 { shortMisses += 1 } }
                if prefix { early += 1 }
                if detected(word,wrong,lang).0 { falseChanges += 1; falseWords.append(word) }
                if word.count >= 5 {
                    let letters = Array(word)
                    let index = letters.count/2
                    var typo = letters
                    typo.remove(at: index)
                    let variant = String(typo)
                    typoTotal += 1
                    if detected(mapped(variant),variant,lang.other).0 { typoHits += 1 }
                }
            }
            print("\(lang.rawValue): tokens=\(tokens.count), unique=\(unique.count), detected=\(hits), early=\(early), missed=\(unique.count-hits), shortMisses=\(shortMisses), falseChanges=\(falseChanges), typo=\(typoHits)/\(typoTotal)")
            print("  missed examples: \(misses.prefix(30).joined(separator: ", "))")
            print("  false changes: \(falseWords.joined(separator: ", "))")
            totalWords += tokens.count; totalUnique += unique.count; totalDetected += hits; totalFalse += falseChanges
        }
        print("Total: \(totalWords) words, \(totalUnique) unique, \(totalDetected) detected, \(totalFalse) false changes. Model-only; not a live typing result.")
    }
}
