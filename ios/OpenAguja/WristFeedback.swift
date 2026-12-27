import Foundation

#if canImport(UIKit)
    import UIKit // beginBackgroundTask (iOS only)
#endif

/// What the wrist is told after an action was sent to the webhook or the
/// Mac daemon. One fixed vocabulary, so each buzz has a single meaning.
enum WristAnswer: String, CaseIterable {
    /// The receiver confirmed: one short buzz.
    case yes
    /// The receiver refused or failed: two short buzzes.
    case no
    /// Nobody can tell (unreachable, timeout, still running): one long buzz.
    case unknown

    /// Motor sequence: (delay in seconds, motor on).
    var motorEvents: [(delay: TimeInterval, on: Bool)] {
        switch self {
        case .yes: return [(0, true), (0.4, false)]
        case .no: return [(0, true), (0.35, false), (0.6, true), (0.95, false)]
        case .unknown: return [(0, true), (1.2, false)]
        }
    }

    /// Reads an HTTP reply. `status`: nil = nothing was sent (missing
    /// configuration), 0 = no HTTP response.
    ///
    /// On 2xx, an explicit `"result": "yes" | "no" | "unknown"` in the body
    /// wins, then `"ok": false` means no — receivers may answer 200 for an
    /// action that failed.
    init(status: Int?, body: [String: Any]?) {
        guard let status else { self = .no; return }
        switch status {
        case 200...299:
            if let raw = body?["result"] as? String, let explicit = WristAnswer(rawValue: raw) {
                self = explicit
            } else if body?["ok"] as? Bool == false {
                self = .no
            } else {
                // 202 Accepted: started, outcome not known yet.
                self = status == 202 ? .unknown : .yes
            }
        // No response, or a gateway/timeout: the action may have run.
        case 0, 408, 502, 503, 504: self = .unknown
        default: self = .no
        }
    }
}

/// A message a webhook explicitly wants on the watch. `message` stays in
/// the phone UI; only `watch_message` crosses to the wrist, so existing
/// receivers never show operational details by accident.
struct WatchMessage: Equatable {
    let title: String
    let body: String

    init(title: String, body: String) {
        self.title = title
        self.body = body
    }

    /// Reads a 2xx webhook reply. Newlines do not render on the ZeTime:
    /// non-empty lines become one comma-separated sentence. The Rust
    /// encoder truncates title/body on UTF-8 boundaries to the wire limit.
    init?(status: Int?, responseBody: [String: Any]?, defaultTitle: String) {
        guard let status, (200...299).contains(status),
              let raw = responseBody?["watch_message"] as? String
        else { return nil }
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let title = defaultTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(title: title.isEmpty ? "OpenAguja" : title, body: lines.joined(separator: ", "))
    }
}

/// Plays answers on the watch motor. The motor runs until it is told to
/// stop, so this holds a background task until the last stop is sent and
/// sends a missed stop again after a reconnection. Main thread only.
final class WristBuzzer {
    private let isReady: () -> Bool
    private let setMotor: (Bool) -> Void
    private var playing = false
    /// Latest answer received while another one plays (older ones drop).
    private var pending: WristAnswer?
    /// The link was down when the motor should have stopped.
    private var missedStop = false

    /// Silence between two answers, also lets the last write go out.
    private static let gap: TimeInterval = 0.6

    init(isReady: @escaping () -> Bool, setMotor: @escaping (Bool) -> Void) {
        self.isReady = isReady
        self.setMotor = setMotor
    }

    func play(_ answer: WristAnswer) {
        guard isReady() else { return }
        guard !playing else { pending = answer; return }
        playing = true

        #if canImport(UIKit)
            var task = UIBackgroundTaskIdentifier.invalid
            task = UIApplication.shared.beginBackgroundTask(withName: "wrist-buzz") { [weak self] in
                self?.motor(false)
                UIApplication.shared.endBackgroundTask(task)
                task = .invalid
            }
        #endif

        let events = answer.motorEvents
        for event in events {
            DispatchQueue.main.asyncAfter(deadline: .now() + event.delay) { self.motor(event.on) }
        }
        let end = (events.last?.delay ?? 0) + Self.gap
        DispatchQueue.main.asyncAfter(deadline: .now() + end) {
            self.playing = false
            if let next = self.pending {
                self.pending = nil
                self.play(next)
            }
            #if canImport(UIKit)
                if task != .invalid {
                    UIApplication.shared.endBackgroundTask(task)
                    task = .invalid
                }
            #endif
        }
    }

    /// Call when the watch is connected again.
    func connectionReady() {
        if missedStop { motor(false) }
    }

    private func motor(_ on: Bool) {
        guard isReady() else {
            if !on { missedStop = true }
            return
        }
        if !on { missedStop = false }
        setMotor(on)
    }
}
