import Foundation

struct PianoDemo: Identifiable, Sendable {
    let id: String
    let title: String.LocalizationValue
    let composer: String.LocalizationValue

    static let repertoire: [PianoDemo] = [
        PianoDemo(id: "bach-bwv772", title: "Invention No. 1, BWV 772", composer: "Johann Sebastian Bach"),
        PianoDemo(id: "debussy-des-pas-sur-la-neige", title: "Des pas sur la neige", composer: "Claude Debussy"),
        PianoDemo(id: "debussy-et-la-lune", title: "Et la lune descend sur le temple qui fut", composer: "Claude Debussy"),
        PianoDemo(id: "ravel-jeux-deau", title: "Jeux d’eau", composer: "Maurice Ravel"),
        PianoDemo(id: "satie-gymnopedie-1", title: "Gymnopédie No. 1", composer: "Erik Satie"),
        PianoDemo(id: "chopin-barcarolle-op60", title: "Barcarolle in F-sharp major, Op. 60", composer: "Frédéric Chopin"),
        PianoDemo(id: "brahms-intermezzo-op117-1", title: "Intermezzo in E-flat major, Op. 117 No. 1", composer: "Johannes Brahms"),
        PianoDemo(id: "bach-bwv795", title: "Sinfonia No. 9, BWV 795", composer: "Johann Sebastian Bach"),
        PianoDemo(id: "scarlatti-sonata-k87", title: "Sonata in B minor, K. 87", composer: "Domenico Scarlatti"),
        PianoDemo(id: "ravel-sonatine-2", title: "Sonatine II. Mouvement de menuet", composer: "Maurice Ravel"),
    ]

    var url: URL? { Bundle.main.url(forResource: id, withExtension: "mid") }

    func displayTitle(in locale: Locale) -> String {
        String(localized: title, locale: locale)
    }

    func displayComposer(in locale: Locale) -> String {
        String(localized: composer, locale: locale)
    }
}
