import Foundation

/// Choosing a mode on the watch: the phone sends the question as a text
/// message, the modes are among the quick replies of the watch, and the
/// reply comes back with its text and the title of the message.
enum ModeQuestion {
    /// Title of the question. The reply carries it back, which tells it
    /// from the reply to a real message.
    static var title: String { String(localized: "Which mode?") }

    /// Replies the watch can hold.
    static let capacity = 10

    /// CRCs of the replies this app added, the only ones it removes.
    static let ownedKey = "modeQuestion.ownedReplies"
    /// Labels last seen among the replies of the watch.
    static let readyKey = "modeQuestion.readyLabels"

    struct Choice: Equatable {
        var label: String
        var mode: RouteMode
        /// Action sent to the webhook before the mode changes.
        var webhook: String?
    }

    /// What the watch offers: each mode, then the extra choices of the modes.
    /// A label counts once, the first wins.
    static func choices(among modes: [RouteMode]) -> [Choice] {
        let all = modes.map { Choice(label: $0.label, mode: $0) }
            + modes.flatMap { mode in mode.choices.map { Choice(label: $0.label, mode: mode, webhook: $0.webhook) } }
        var seen = Set<String>()
        return Array(all.filter { !$0.label.isEmpty && seen.insert($0.label).inserted }.prefix(capacity))
    }

    struct Edits: Equatable {
        var delete: [UInt16] = []
        /// In order; `slot` counts from 1, later replies move down.
        var insert: [Insertion] = []
        struct Insertion: Equatable {
            var slot: Int
            var crc: UInt16
        }
    }

    /// Changes that put `wanted` on the watch, first in its list. Replies
    /// of the wearer are never removed: `nil` when there is no room left.
    /// Nothing changes when all are there, whatever their order, since each
    /// edit rewrites the flash of the watch.
    static func edits(current: [UInt16], wanted: [UInt16], owned: Set<UInt16>) -> Edits? {
        var edits = Edits()
        edits.delete = current.filter { owned.contains($0) && !wanted.contains($0) }
        var list = current.filter { !edits.delete.contains($0) }
        for (i, crc) in wanted.enumerated() where !list.contains(crc) {
            let slot = min(i, list.count) + 1
            edits.insert.append(.init(slot: slot, crc: crc))
            list.insert(crc, at: slot - 1)
        }
        return list.count <= capacity ? edits : nil
    }
}
