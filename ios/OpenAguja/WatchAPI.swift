import Foundation

#if canImport(OpenAgujaCore)
    import OpenAgujaCore
#endif

/// Opérations de haut niveau au-dessus des échanges requête/réponse.
extension ZeTimeBluetoothManager {
    @MainActor
    func readSetting(_ kind: SettingKind) async throws -> SettingValue {
        let payload = try await request(.readSetting(setting: kind), label: String(localized: "Reading \(kind)"))
        return try parseSetting(setting: kind, payload: payload)
    }

    /// Lit tous les réglages ; un réglage illisible est journalisé et omis.
    @MainActor
    func readAllSettings() async -> [SettingKind: SettingValue] {
        var values: [SettingKind: SettingValue] = [:]
        let kinds: [SettingKind] = [
            .timeSurface, .signaling, .doNotDisturb, .analogMode, .activityTracking, .screenTime,
            .wrist, .heartRateInterval, .inactivity, .caloriesType, .displayOnMovement,
            .notificationSwitches, .sleepSwitches, .autoSleepWindow,
            .units, .volume, .brightness, .snooze, .textSize,
        ]
        for kind in kinds {
            do {
                values[kind] = try await readSetting(kind)
            } catch {
                log.add(.error, "Setting \(kind): \(error.localizedDescription)")
            }
        }
        return values
    }

    /// Do-not-disturb hours at `now`, from the last reading: asks nothing
    /// to the watch. False when it was never read.
    func lastKnownQuiet(now: Date = Date()) -> Bool {
        guard case .doNotDisturb(true, let start, let end)? = lastDoNotDisturb else { return false }
        let time = Calendar.current.dateComponents([.hour, .minute], from: now)
        return ActionRouter.isQuiet(at: (time.hour ?? 0) * 60 + (time.minute ?? 0),
                                    from: Int(start.hour) * 60 + Int(start.minute),
                                    to: Int(end.hour) * 60 + Int(end.minute))
    }

    /// Category under which a message shows on the watch right now, `nil`
    /// if none does. The watch answers OK but shows nothing during
    /// do-not-disturb, or when the category of the message is off.
    /// `kinds`: accepted categories, the preferred one first.
    @MainActor
    func visibleMessageKind(
        among kinds: [NotificationKind] = [.social, .sms, .email], now: Date = Date()
    ) async -> NotificationKind? {
        if let setting = try? await readSetting(.doNotDisturb) { lastDoNotDisturb = setting }
        if lastKnownQuiet(now: now) { return nil }
        guard case .notificationSwitches(_, _, let sms, let social, let email, _)?
            = try? await readSetting(.notificationSwitches) else { return kinds.first }
        return kinds.first { ($0 == .social && social) || ($0 == .sms && sms) || ($0 == .email && email) }
    }

    @MainActor
    func readButtons() async throws -> [ButtonFunction] {
        parseButtonFunctions(payload: try await request(.getButtonFunctions, label: String(localized: "Reading buttons")))
    }

    /// Relit la table 0x2E dans le cache utilisé par la télémétrie
    /// `button` (après un remap fait depuis cette app ou ailleurs).
    @MainActor
    func refreshButtonFunctions() async {
        buttonFunctions = (try? await readButtons()) ?? buttonFunctions
    }

    /// Alarmes : nombre via 0x91, puis 0x97 diffuse une trame par alarme.
    @MainActor
    func readAlarms() async throws -> [AlarmEntry] {
        let countPayload = try await request(.getAlarmCount, label: String(localized: "Alarm count"))
        let count = Int(countPayload.first ?? 0)
        guard count > 0 else { return [] }
        var seen = 0
        let collected = try await collect(.getAlarms, label: String(localized: "Alarms"), idleTimeout: 6) { _ in
            seen += 1
            return seen >= count
        }
        guard collected.complete else {
            throw WatchError.invalid("Alarms: \(collected.payloads.count) received of \(count)")
        }
        return collected.payloads.compactMap { try? parseAlarm(payload: $0) }.sorted { $0.slot < $1.slot }
    }

    struct ActivityDump {
        var steps: [StepRecord] = []
        var sleep: [SleepRecord] = []
        var heartRate: [HeartRateRecord] = []

        /// Distinct records received from a store. A lost frame leaves a
        /// hole in the indexes, which the last index alone does not show.
        func received(_ store: WatchStore) -> Int {
            switch store {
            case .steps: return Set(steps.map(\.index)).count
            case .sleep: return Set(sleep.map(\.index)).count
            case .heartRate: return Set(heartRate.map(\.index)).count
            }
        }
    }

    /// Records waiting in each store of the watch (0x52).
    @MainActor
    func recordCounts() async throws -> [WatchStore: Int] {
        let available = try parseAvailableData(payload: await request(.getAvailableData, label: String(localized: "Available data")))
        return [.steps: Int(available.steps), .sleep: Int(available.sleep), .heartRate: Int(available.heartRate)]
    }

    /// Reads one store. Each record carries its index: the collection ends
    /// once it reaches the announced count (like the CLI and Gadgetbridge).
    @MainActor
    func fetch(_ store: WatchStore, count: Int) async throws -> ActivityDump {
        var dump = ActivityDump()
        guard count > 0 else { return dump }
        switch store {
        case .steps:
            dump.steps = try await collect(.getStepData, label: store.label) { p in
                Int((try? parseStepRecord(payload: p))?.index ?? 0) >= count
            }.payloads.compactMap { try? parseStepRecord(payload: $0) }
        case .sleep:
            dump.sleep = try await collect(.getSleepData, label: store.label) { p in
                Int((try? parseSleepRecord(payload: p))?.index ?? 0) >= count
            }.payloads.compactMap { try? parseSleepRecord(payload: $0) }
        case .heartRate:
            dump.heartRate = try await collect(.getHeartRateData, label: store.label) { p in
                Int((try? parseHeartRateRecords(payload: p))?.last?.index ?? 0) >= count
            }.payloads.flatMap { (try? parseHeartRateRecords(payload: $0)) ?? [] }
        }
        return dump
    }

    /// Erases one store. The day's totals on the watch's own screens are
    /// kept elsewhere and do not change.
    @MainActor
    func clear(_ store: WatchStore) async throws {
        switch store {
        case .steps: try await perform(.deleteStepData, label: String(localized: "Clear steps"))
        case .sleep: try await perform(.deleteSleepData, label: String(localized: "Clear sleep"))
        case .heartRate: try await perform(.deleteHeartRateData, label: String(localized: "Clear HR"))
        }
    }

    @MainActor
    func batteryLevel() async -> Int? {
        (try? await request(.getBattery, label: String(localized: "Battery")))?.first.map(Int.init)
    }

    /// Cardio seul : saute les centaines de records de pas/sommeil —
    /// ~10 records au lieu de ~300 pour la FCR et les sessions.
    @MainActor
    func fetchHeartRate() async throws -> [HeartRateRecord] {
        try await fetch(.heartRate, count: recordCounts()[.heartRate] ?? 0).heartRate
    }

    /// Réponses rapides stockées sur la montre : métadonnées 0xDA puis
    /// une trame 0xDB par entrée. Chaque SET réécrit la zone flash
    /// 0xA2000 — les opérations d'écriture sont dans `QuickRepliesView`.
    @MainActor
    func readQuickReplies() async throws -> [QuickReply] {
        let metaPayload = try await request(.getQuickReplies, label: String(localized: "Quick replies"))
        let meta = try parseQuickReplyMeta(payload: metaPayload)
        guard !meta.crcs.isEmpty else { return [] }
        var seen = 0
        let collected = try await collect(.getQuickReply(crc: nil), label: String(localized: "Quick replies"), idleTimeout: 10) { _ in
            seen += 1
            return seen >= meta.crcs.count
        }
        guard collected.complete else {
            throw WatchError.invalid("Replies: \(collected.payloads.count) received of \(meta.crcs.count)")
        }
        return collected.payloads.compactMap { try? parseQuickReply(payload: $0) }.sorted { $0.index < $1.index }
    }

    /// Puts `texts` among the quick replies of the watch, first in the
    /// list, and leaves those of the wearer alone. Writes only what is
    /// missing: each edit rewrites the flash of the watch.
    @MainActor
    func ensureQuickReplies(_ texts: [String], defaults: UserDefaults = .standard) async throws {
        let label = String(localized: "Quick replies")
        let wanted = Dictionary(texts.map { (quickReplyCrc(text: $0), $0) }, uniquingKeysWith: { first, _ in first })
        let current = try parseQuickReplyMeta(payload: await request(.getQuickReplies, label: label)).crcs
        var owned = Set((defaults.array(forKey: ModeQuestion.ownedKey) as? [Int] ?? []).map { UInt16(truncatingIfNeeded: $0) })
        guard let edits = ModeQuestion.edits(current: current, wanted: texts.map { quickReplyCrc(text: $0) }, owned: owned) else {
            throw WatchError.invalid(String(localized: "Not enough room for the modes in the quick replies of the watch (10 at most)"))
        }
        if edits != .init(), !current.isEmpty {
            // Kept in the log, in case one had to be typed again.
            let before = try await readQuickReplies()
            log.add(.info, "Quick replies before the change: \(before.map(\.text).joined(separator: " | "))")
        }
        for crc in edits.delete {
            try await perform(.deleteQuickReply(crc: crc), label: label)
            owned.remove(crc)
            defaults.set(owned.map(Int.init), forKey: ModeQuestion.ownedKey)
        }
        for insertion in edits.insert {
            guard let text = wanted[insertion.crc] else { continue }
            try await perform(.insertQuickReply(index: UInt8(insertion.slot), text: text), label: label)
            owned.insert(insertion.crc)
            defaults.set(owned.map(Int.init), forKey: ModeQuestion.ownedKey)
        }
        // Spares a round trip when the reply comes back.
        quickReplyCache.merge(wanted) { $1 }
    }

    /// Objectifs quotidiens relus sur la montre (0x50) — 5 valeurs.
    @MainActor
    func readGoals() async throws -> Goals {
        try parseGoals(payload: await request(.getGoals, label: String(localized: "Goals")))
    }

    /// Profil utilisateur relu sur la montre (0x30).
    @MainActor
    func readUserInfo() async throws -> UserInfo {
        try parseUserInfo(payload: await request(.getUserInfo, label: String(localized: "Profile")))
    }

    /// Configuration du mode nuit (0x21) : couleur + bague de graduations.
    @MainActor
    func readNightMode() async throws -> NightMode {
        try parseNightMode(payload: await request(.getNightMode, label: String(localized: "Night mode")))
    }

    /// Fuseau secondaire (ligne « ville » des cadrans numériques).
    @MainActor
    func setHomeCity(_ timeZone: TimeZone, city: String) async throws {
        let minutes = Int16(timeZone.secondsFromGMT() / 60)
        try await perform(.setTimezone(offsetMinutes: minutes, city: city), label: String(localized: "Second time zone"))
    }
}

extension WatchDateTime {
    /// Date locale (la montre stocke l'heure murale, sans fuseau).
    var date: Date? {
        var c = DateComponents()
        c.year = Int(year)
        c.month = Int(month)
        c.day = Int(day)
        c.hour = Int(hour)
        c.minute = Int(minute)
        c.second = Int(second)
        return Calendar.current.date(from: c)
    }

    init(date: Date) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        self.init(
            year: UInt16(c.year ?? 2000),
            month: UInt8(c.month ?? 1),
            day: UInt8(c.day ?? 1),
            hour: UInt8(c.hour ?? 0),
            minute: UInt8(c.minute ?? 0),
            second: UInt8(c.second ?? 0)
        )
    }
}

extension ClockTime {
    var date: Date {
        Calendar.current.date(from: DateComponents(hour: Int(hour), minute: Int(minute))) ?? Date()
    }

    init(date: Date) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        self.init(hour: UInt8(c.hour ?? 0), minute: UInt8(c.minute ?? 0))
    }

    var label: String { String(format: "%02d:%02d", hour, minute) }
}
