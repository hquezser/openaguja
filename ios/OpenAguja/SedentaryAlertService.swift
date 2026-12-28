import Foundation

/// Pure decision logic for the sedentary-focus alert. Kept separate from
/// BLE so the smoke tests can exercise every branch without a watch.
enum SedentaryAlertLogic {
    /// Required continuous time without a positive step record.
    static let window: TimeInterval = 90 * 60
    /// Minimum time between two invitations. Equal to `window`: if the
    /// wearer walks right after the alert, the next tunnel can only be
    /// detected once the cooldown has elapsed anyway.
    static let cooldown: TimeInterval = 90 * 60
    /// A just-finished sync is the only proof that the local step/HR
    /// series is complete. Older data may miss a very recent walk.
    static let syncFreshness: TimeInterval = 5 * 60
    /// Heart-rate evidence is a median over roughly three samples at
    /// 10–15 minutes, not a single noisy reading.
    static let heartRateEvidenceWindow: TimeInterval = 50 * 60
    static let heartRateFreshness: TimeInterval = 30 * 60
    static let requiredHeartRateSamples = 3
    /// Elevation over the measured resting heart rate, in bpm.
    static let elevationAboveResting = 10
    /// Intervals dense enough for the feature. 10/15 min are the intended
    /// desk-mode values; 5 min works too (at its battery cost).
    static let denseEnoughMinutes: Set<Int> = [5, 10, 15]
    /// Small tolerance for watch/phone clock skew.
    static let futureTolerance: TimeInterval = 5 * 60

    struct Due: Equatable {
        var inactiveMinutes: Int
        var medianHeartRate: Int
        var restingHeartRate: Int
    }

    enum Skip: Equatable {
        case disabled
        case samplingTooSparse
        case syncFailed
        case staleSync
        case stepDataGap
        case missingRestingHeartRate
        case movement
        case staleHeartRate
        case insufficientHeartRate
        case heartRateNotElevated
        case cooldown
    }

    enum Outcome: Equatable {
        case due(Due)
        case skipped(Skip)
    }

    /// Evaluates the last completed activity sync. The positive-step test
    /// deliberately ignores zero-step records: the exact cadence of the
    /// watch's activity records is undocumented, but a walk necessarily
    /// leaves a positive record when the sync is complete.
    static func evaluate(
        now: Date,
        syncedAt: Date?,
        syncSucceeded: Bool,
        enabled: Bool,
        samplingMinutes: Int,
        steps: [ActivityStore.StepSample],
        stepSeriesComplete: Bool,
        heartRate: [ActivityStore.HeartRateSample],
        restingHeartRate: ActivityStore.HeartRateSample?,
        lastAlertAt: Date?
    ) -> Outcome {
        guard enabled else { return .skipped(.disabled) }
        guard denseEnoughMinutes.contains(samplingMinutes) else { return .skipped(.samplingTooSparse) }
        guard syncSucceeded else { return .skipped(.syncFailed) }
        guard let syncedAt else { return .skipped(.staleSync) }
        let syncAge = now.timeIntervalSince(syncedAt)
        guard syncAge >= -futureTolerance, syncAge <= syncFreshness else { return .skipped(.staleSync) }
        guard stepSeriesComplete else { return .skipped(.stepDataGap) }
        guard let restingHeartRate, restingHeartRate.bpm > 0 else { return .skipped(.missingRestingHeartRate) }
        if let lastAlertAt, now.timeIntervalSince(lastAlertAt) < cooldown {
            return .skipped(.cooldown)
        }

        let futureLimit = now.addingTimeInterval(futureTolerance)
        let windowStart = now.addingTimeInterval(-window)
        let movement = steps.filter { $0.steps > 0 && $0.date <= futureLimit }
        if movement.contains(where: { $0.date >= windowStart }) {
            return .skipped(.movement)
        }

        let heartRateStart = now.addingTimeInterval(-heartRateEvidenceWindow)
        let recentHeartRate = heartRate.filter { $0.date >= heartRateStart && $0.date <= futureLimit }
        guard let latestHeartRate = recentHeartRate.map(\.date).max(),
              now.timeIntervalSince(latestHeartRate) <= heartRateFreshness
        else { return .skipped(.staleHeartRate) }
        guard recentHeartRate.count >= requiredHeartRateSamples else { return .skipped(.insufficientHeartRate) }

        let median = median(recentHeartRate.map(\.bpm))
        guard median >= restingHeartRate.bpm + elevationAboveResting else {
            return .skipped(.heartRateNotElevated)
        }

        let inactiveMinutes: Int
        if let lastMovement = movement.map(\.date).max() {
            inactiveMinutes = max(Int(window / 60), Int(now.timeIntervalSince(lastMovement) / 60))
        } else {
            inactiveMinutes = Int(window / 60)
        }
        return .due(Due(
            inactiveMinutes: inactiveMinutes,
            medianHeartRate: median,
            restingHeartRate: restingHeartRate.bpm
        ))
    }

    private static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[middle] }
        return Int(((Double(sorted[middle - 1]) + Double(sorted[middle])) / 2).rounded())
    }
}

/// Sends the discretionary walk invitation after an activity sync. The
/// service never polls the watch by itself: activity records only exist
/// phone-side once `ActivityStore` has synced them, so evaluation is done
/// right after syncs and when a sedentary-enabled mode becomes active.
@MainActor
final class SedentaryAlertService: ObservableObject {
    /// While a mode opts in, activity syncs are allowed this often. It is
    /// a freshness budget, not a scheduler guarantee: iOS can still keep
    /// the app suspended in the background.
    static let syncAgeWhenEnabled: TimeInterval = 20 * 60

    private static let lastAlertKey = "sedentary.lastAlertAt"

    @Published private(set) var lastOutcome: SedentaryAlertLogic.Outcome?

    private let activity: ActivityStore
    private let watch: ZeTimeBluetoothManager
    private let log: LogStore
    private let defaults: UserDefaults

    init(
        activity: ActivityStore,
        watch: ZeTimeBluetoothManager,
        log: LogStore,
        defaults: UserDefaults = .standard
    ) {
        self.activity = activity
        self.watch = watch
        self.log = log
        self.defaults = defaults
    }

    /// Evaluates the archive and sends the watch message when due.
    /// `samplingMinutes` is the effective HR interval (mode override, or
    /// the energy profile when the mode does not override it).
    func evaluate(mode: RouteMode, samplingMinutes: Int, now: Date = Date()) async {
        guard mode.bindings.sedentaryAlert else { return }
        let stepSeriesComplete = !activity.fullStores.contains(.steps)
            && (activity.fullStoreSeenAt[.steps].map {
                now.timeIntervalSince($0) >= SedentaryAlertLogic.window
            } ?? true)
        let outcome = SedentaryAlertLogic.evaluate(
            now: now,
            syncedAt: activity.lastSync,
            syncSucceeded: activity.lastError == nil,
            enabled: true,
            samplingMinutes: samplingMinutes,
            steps: activity.steps,
            stepSeriesComplete: stepSeriesComplete,
            heartRate: activity.heartRate,
            restingHeartRate: activity.restingHeartRate,
            lastAlertAt: defaults.object(forKey: Self.lastAlertKey) as? Date
        )
        lastOutcome = outcome
        guard case .due(let due) = outcome else {
            if case .skipped(let skip) = outcome {
                log.add(.info, "Sedentary check: \(skip)")
            }
            return
        }
        guard watch.isReady else {
            log.add(.info, "Sedentary alert due but the watch is not connected")
            return
        }
        guard let kind = await watch.visibleMessageKind() else {
            log.add(.info, "Sedentary alert skipped: the watch hides messages (do not disturb, or categories off)")
            return
        }
        watch.sendNotification(
            kind: kind,
            title: String(localized: "Walk break?"),
            body: String(localized: "No steps for 90 min — try 5 minutes.")
        )
        defaults.set(now, forKey: Self.lastAlertKey)
        log.add(.event, "Sedentary alert sent: \(due.inactiveMinutes) min without steps, median HR \(due.medianHeartRate) vs resting \(due.restingHeartRate)")
    }
}
