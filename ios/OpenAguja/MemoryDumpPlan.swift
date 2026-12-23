import Foundation

/// Découpe un dump mémoire (0xEE) en lectures reconnaissables.
///
/// La réponse de la montre ne contient pas l'adresse lue : une réponse en
/// retard passait donc pour celle de l'adresse suivante et décalait tout le
/// reste du dump. Chaque lecture demande une longueur différente des
/// précédentes, ce qui suffit à écarter une réponse qui n'est pas la sienne.
struct MemoryDumpPlan {
    static let maxLength: UInt32 = 0x40
    /// Longueurs récentes à ne pas réutiliser.
    private static let memory = 6

    let start: UInt32
    let end: UInt32
    private var recent: [UInt32] = []

    init(start: UInt32, end: UInt32) {
        self.start = start
        self.end = end
    }

    /// Prochaine lecture couvrant `cursor` (reprises comprises). Près de la
    /// fin, elle peut recommencer un peu avant `cursor`, jamais avant `start`.
    mutating func next(cursor: UInt32) -> (addr: UInt32, length: UInt32) {
        let left = end - cursor
        let top = min(Self.maxLength, left)
        var read = (addr: cursor, length: top)
        if let fresh = (1...top).last(where: { !recent.contains($0) }) {
            read.length = fresh
        } else if let longer = (top...Self.maxLength).first(where: { !recent.contains($0) }), longer <= end - start {
            read = (end - longer, longer)
        }
        recent.append(read.length)
        if recent.count > Self.memory { recent.removeFirst() }
        return read
    }

    /// Vrai si `frame` est la réponse complète à une lecture de `length`.
    static func accepts(frame: Data, length: UInt32) -> Bool {
        frame.count == Int(length) + 6 && frame.last == 0x8F
    }
}
