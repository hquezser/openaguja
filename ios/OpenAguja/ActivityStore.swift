import Foundation

#if canImport(OpenAgujaCore)
    import OpenAgujaCore
#endif

/// The three record stores of the watch. Once one is full the watch drops
/// every new record without a word, until the store is cleared.
enum WatchStore: String, Codable, CaseIterable {
    case steps, sleep, heartRate

    /// Size in firmware 2.0.55 (docs/PROTOCOL.md).
    var capacity: Int { self == .steps ? 409 : 1024 }

    var label: String {
        switch self {
        case .steps: return String(localized: "Steps")
        case .sleep: return String(localized: "Sleep")
        case .heartRate: return String(localized: "Cardio")
        }
    }
}

/// Records held by each store of the watch, by its own count (0x52).
struct WatchMemory: Codable, Equatable {
    var counts: [WatchStore: Int]
    var readAt: Date
    /// Last time the watch confirmed that a clear had worked.
    var emptiedAt: Date?
}

/// What a sync needs from the watch: the Bluetooth manager, or an imitation
/// in the tests.
@MainActor
protocol ActivitySource {
    var isReady: Bool { get }
    func recordCounts() async throws -> [WatchStore: Int]
    func fetch(_ store: WatchStore, count: Int) async throws -> ZeTimeBluetoothManager.ActivityDump
    func clear(_ store: WatchStore) async throws
    func batteryLevel() async -> Int?
}

extension ZeTimeBluetoothManager: ActivitySource {}

/// Historique d'activité récupéré de la montre (pas, sommeil, cardio),
/// dédoublonné par horodatage et persisté dans Application Support.
final class ActivityStore: ObservableObject {
    struct StepSample: Codable, Hashable {
        let date: Date
        let steps: Int
        let calories: Int
        let distanceM: Int
        let activeMin: Int
    }

    struct SleepSample: Codable, Hashable {
        let date: Date
        /// 0 profond, 1 léger, autre = code brut.
        let kind: Int
    }

    struct HeartRateSample: Codable, Hashable {
        let date: Date
        let bpm: Int
    }

    struct BatterySample: Codable, Hashable {
        let date: Date
        let level: Int
    }

    struct DayTotal: Identifiable {
        let day: Date
        let steps: Int
        let calories: Int
        let distanceM: Int
        let activeMin: Int
        var id: Date { day }
    }

    private struct Archive: Codable {
        var steps: [StepSample] = []
        var sleep: [SleepSample] = []
        var heartRate: [HeartRateSample] = []
        var restingHeartRate: HeartRateSample?
        var battery: [BatterySample] = []
        var lastSync: Date?
        var fullStores: Set<WatchStore>?
        /// Last time each store was seen full (or cleared after being full).
        /// Unlike `fullStores`, this survives the clear: records that were
        /// dropped while the store was full leave a permanent gap.
        var fullStoreSeenAt: [WatchStore: Date]?
        var memory: WatchMemory?
    }

    @Published private(set) var steps: [StepSample] = []
    @Published private(set) var sleep: [SleepSample] = []
    @Published private(set) var heartRate: [HeartRateSample] = []
    /// FCR mesurée par le one-shot `HeartRateService` (nil = jamais faite).
    @Published private(set) var restingHeartRate: HeartRateSample?
    /// Historique batterie (~240 relevés ≈ 30 jours à une synchro/3 h).
    @Published private(set) var batteryHistory: [BatterySample] = []
    @Published private(set) var lastSync: Date?
    @Published private(set) var syncing = false
    @Published var lastError: String?
    /// Stores left full by the last sync: the watch no longer records there.
    @Published private(set) var fullStores: Set<WatchStore> = []
    /// Last time each store was seen full (or cleared after being full).
    /// Kept after the clear because the records dropped while it was full
    /// are a gap that no later sync can repair.
    @Published private(set) var fullStoreSeenAt: [WatchStore: Date] = [:]
    /// What the watch last said it holds. Never deduced from a clear: the
    /// zeros shown after one are the watch's own answer.
    @Published private(set) var memory: WatchMemory?
    /// Efface les données de la montre après une synchro réussie (option
    /// Gadgetbridge « ne pas garder les données sur la montre »). On unless
    /// turned off: a watch that is never cleared ends up full.
    @Published var deleteAfterSync: Bool {
        didSet { defaults.set(deleteAfterSync, forKey: Self.deleteKey) }
    }

    /// Awaited right before each stream of records. Nothing may be sent to the
    /// watch during one, so this is where a mode change gets through.
    var beforeStream: (@MainActor () async -> Void)?

    private static let deleteKey = "activity.deleteAfterSync"
    private let fileURL: URL?
    private let log: LogStore
    private let defaults: UserDefaults
    /// False while the archive exists but cannot be read (iPhone not unlocked
    /// since it restarted): saving would then replace the whole history.
    private var loaded = false

    init(log: LogStore, fileURL: URL? = ActivityStore.defaultFileURL(), defaults: UserDefaults = .standard) {
        self.log = log
        self.fileURL = fileURL
        self.defaults = defaults
        deleteAfterSync = defaults.object(forKey: Self.deleteKey) as? Bool ?? true
        loaded = load()
    }

    /// Adds the archive to what is in memory. False if it is there but cannot
    /// be read yet. A damaged one is set aside, never overwritten: the watch
    /// no longer holds what it contains.
    private func load() -> Bool {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return true }
        guard let data = try? Data(contentsOf: fileURL) else { return false }
        guard let archive = try? JSONDecoder().decode(Archive.self, from: data) else {
            let aside = fileURL.deletingPathExtension()
                .appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
            log.add(.error, "Activity history unreadable, set aside as \(aside.lastPathComponent)")
            return (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil
        }
        steps = Self.merged(archive.steps, steps, key: \.date)
        sleep = Self.merged(archive.sleep, sleep, key: \.date)
        heartRate = Self.merged(archive.heartRate, heartRate, key: \.date)
        restingHeartRate = restingHeartRate ?? archive.restingHeartRate
        batteryHistory = archive.battery + batteryHistory
        lastSync = lastSync ?? archive.lastSync
        fullStores = archive.fullStores ?? []
        fullStoreSeenAt = archive.fullStoreSeenAt ?? [:]
        memory = memory ?? archive.memory
        return true
    }

    static func defaultFileURL() -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("zetime-activity.json")
    }

    @MainActor
    func sync(from watch: ActivitySource) async {
        guard watch.isReady else {
            lastError = WatchError.notConnected.localizedDescription
            return
        }
        // Two syncs at once would read everything twice.
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            var cleared: [WatchStore: Int] = [:]
            for store in WatchStore.allCases { cleared[store] = try await sync(store, from: watch) }
            // Ask the watch again: its own count is the proof it was emptied.
            if !cleared.isEmpty, let counts = try? await readCounts(from: watch),
               cleared.allSatisfy({ counts[$0.key, default: .max] < $0.value })
            {
                memory?.emptiedAt = Date()
            }
            lastSync = Date()
            save()
            lastError = nil
            if let level = await watch.batteryLevel() { recordBattery(level) }
        } catch {
            save()
            lastError = error.localizedDescription
            log.add(.error, "Activity sync: \(error.localizedDescription)")
        }
    }

    /// Reads one store into the archive, then clears it on the watch, but
    /// only once every record it holds is saved on the iPhone. Returns how
    /// many records were cleared, nil if none.
    @MainActor
    private func sync(_ store: WatchStore, from watch: ActivitySource) async throws -> Int? {
        let count = try await readCounts(from: watch)[store] ?? 0
        let wasFull = count >= store.capacity
        if wasFull {
            fullStores.insert(store)
            if fullStoreSeenAt[store] == nil { fullStoreSeenAt[store] = Date() }
        } else {
            fullStores.remove(store)
        }
        guard count > 0 else { return nil }

        await beforeStream?()
        let dump = try await watch.fetch(store, count: count)
        merge(dump)
        let received = dump.received(store)
        log.add(.info, "Activity: \(received) of \(count) \(store.rawValue) records")
        if wasFull { log.add(.error, "The watch's \(store.rawValue) memory was full: it had stopped recording") }

        guard deleteAfterSync else { return nil }
        guard received >= count, save() else {
            log.add(.error, "\(store.rawValue): not everything was saved, records left on the watch")
            return nil
        }
        // A record added while the others were coming in is not here yet.
        guard try await readCounts(from: watch)[store] == count else {
            log.add(.info, "\(store.rawValue): new record during the sync, cleared next time")
            return nil
        }
        try await watch.clear(store)
        fullStores.remove(store)
        if wasFull { fullStoreSeenAt[store] = Date() }
        return count
    }

    @MainActor
    private func readCounts(from watch: ActivitySource) async throws -> [WatchStore: Int] {
        let counts = try await watch.recordCounts()
        memory = WatchMemory(counts: counts, readAt: Date(), emptiedAt: memory?.emptiedAt)
        return counts
    }

    func merge(_ dump: ZeTimeBluetoothManager.ActivityDump) {
        let newSteps = dump.steps.compactMap { r -> StepSample? in
            guard let date = r.time.date else { return nil }
            return StepSample(date: date, steps: Int(r.steps), calories: Int(r.calories), distanceM: Int(r.distanceM), activeMin: Int(r.activeMin))
        }
        let newSleep = dump.sleep.compactMap { r -> SleepSample? in
            guard let date = r.time.date else { return nil }
            let kind: Int
            switch r.kind {
            case .deep: kind = 0
            case .light: kind = 1
            case .begin: kind = 10
            case .end: kind = 11
            case .unknown(let code): kind = Int(code)
            }
            return SleepSample(date: date, kind: kind)
        }
        let newHR = dump.heartRate.compactMap { r -> HeartRateSample? in
            guard let date = r.time.date, r.bpm > 0 else { return nil }
            return HeartRateSample(date: date, bpm: Int(r.bpm))
        }
        steps = Self.merged(steps, newSteps, key: \.date)
        sleep = Self.merged(sleep, newSleep, key: \.date)
        heartRate = Self.merged(heartRate, newHR, key: \.date)
    }

    /// Fusionne des records cardio seuls (lecture cardio-only).
    func mergeHeartRate(_ records: [HeartRateRecord]) {
        let samples = records.compactMap { r -> HeartRateSample? in
            guard let date = r.time.date, r.bpm > 0 else { return nil }
            return HeartRateSample(date: date, bpm: Int(r.bpm))
        }
        heartRate = Self.merged(heartRate, samples, key: \.date)
        save()
    }

    /// Fusion par horodatage : la nouvelle valeur remplace l'ancienne.
    static func merged<T>(_ old: [T], _ new: [T], key: KeyPath<T, Date>) -> [T] {
        var byDate: [Date: T] = [:]
        for item in old + new {
            byDate[item[keyPath: key]] = item
        }
        return byDate.values.sorted { $0[keyPath: key] < $1[keyPath: key] }
    }

    /// Totaux par jour, du plus ancien au plus récent, sur `days` jours.
    func dailyTotals(days: Int = 7, now: Date = Date()) -> [DayTotal] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        return (0..<days).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today),
                  let next = calendar.date(byAdding: .day, value: 1, to: day)
            else { return nil }
            let samples = steps.filter { $0.date >= day && $0.date < next }
            return DayTotal(
                day: day,
                steps: samples.reduce(0) { $0 + $1.steps },
                calories: samples.reduce(0) { $0 + $1.calories },
                distanceM: samples.reduce(0) { $0 + $1.distanceM },
                activeMin: samples.reduce(0) { $0 + $1.activeMin }
            )
        }
    }

    /// Totaux d'une journée précise (zéros si aucune donnée ce jour-là).
    func dayTotal(on day: Date) -> DayTotal {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        guard let next = calendar.date(byAdding: .day, value: 1, to: start) else {
            return DayTotal(day: start, steps: 0, calories: 0, distanceM: 0, activeMin: 0)
        }
        let samples = steps.filter { $0.date >= start && $0.date < next }
        return DayTotal(
            day: start,
            steps: samples.reduce(0) { $0 + $1.steps },
            calories: samples.reduce(0) { $0 + $1.calories },
            distanceM: samples.reduce(0) { $0 + $1.distanceM },
            activeMin: samples.reduce(0) { $0 + $1.activeMin }
        )
    }

    /// Jours avec au moins une donnée, du plus ancien au plus récent —
    /// borne le sélecteur de `DayDetailView`.
    func daysWithData() -> [Date] {
        let calendar = Calendar.current
        var days = Set<Date>()
        for s in steps { days.insert(calendar.startOfDay(for: s.date)) }
        for s in sleep { days.insert(calendar.startOfDay(for: s.date)) }
        for s in heartRate { days.insert(calendar.startOfDay(for: s.date)) }
        return days.sorted()
    }

    func heartRate(on day: Date) -> [HeartRateSample] {
        let calendar = Calendar.current
        return heartRate.filter { calendar.isDate($0.date, inSameDayAs: day) }
    }

    /// Nuit se terminant le jour donné (de 18 h la veille à 12 h) :
    /// minutes de sommeil profond, léger et éveillé, à partir des
    /// transitions. `nil` sans au moins deux marqueurs.
    func sleepSummary(endingOn day: Date) -> (deep: Int, light: Int, awake: Int)? {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .hour, value: -6, to: calendar.startOfDay(for: day))!
        let end = calendar.date(byAdding: .hour, value: 12, to: calendar.startOfDay(for: day))!
        let samples = sleep.filter { $0.date >= start && $0.date < end }
        guard samples.count > 1 else { return nil }
        var deep = 0
        var light = 0
        var awake = 0
        for (a, b) in zip(samples, samples.dropFirst()) {
            let minutes = Int(b.date.timeIntervalSince(a.date) / 60)
            guard minutes < 180 else { continue } // trou de données
            // Kinds stockés (voir `merge`) : 0 = profond, 1 = léger,
            // 2/3/4 = éveillé (variantes protocole brutes), 10/11 =
            // marqueurs début/fin, autres codes bruts ignorés.
            if a.kind == 0 { deep += minutes }
            else if a.kind == 1 { light += minutes }
            else if (2...4).contains(a.kind) { awake += minutes }
        }
        return (deep, light, awake)
    }

    /// Bornes de la nuit se terminant le jour donné (même fenêtre que
    /// `sleepSummary`) : coucher = marqueur `begin` (kind 10) à défaut
    /// premier segment de sommeil, lever = marqueur `end` (kind 11) à
    /// défaut dernier segment. Chaque borne reste `nil` sans donnée.
    func sleepWindow(endingOn day: Date) -> (bedtime: Date?, wake: Date?) {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .hour, value: -6, to: calendar.startOfDay(for: day))!
        let end = calendar.date(byAdding: .hour, value: 12, to: calendar.startOfDay(for: day))!
        let samples = sleep.filter { $0.date >= start && $0.date < end }
        let segments = samples.filter { (0...4).contains($0.kind) }.map(\.date)
        return (
            samples.filter { $0.kind == 10 }.map(\.date).min() ?? segments.min(),
            samples.filter { $0.kind == 11 }.map(\.date).max() ?? segments.max()
        )
    }

    /// Export CSV (pas puis cardio) pour la feuille de partage.
    func exportCSV() -> URL? {
        let f = ISO8601DateFormatter()
        var lines = ["type,date,value,calories,distance_m,active_minutes"]
        lines += steps.map { "steps,\(f.string(from: $0.date)),\($0.steps),\($0.calories),\($0.distanceM),\($0.activeMin)" }
        lines += heartRate.map { "heart_rate,\(f.string(from: $0.date)),\($0.bpm),,," }
        lines += sleep.map { "sleep,\(f.string(from: $0.date)),\($0.kind),,," }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zetime-activity.csv")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    /// FCR mesurée par le one-shot : échantillon daté du relevé + ajout
    /// à la série cardio, puis persistance.
    func recordRestingHeartRate(_ bpm: Int, at date: Date = Date()) {
        let sample = HeartRateSample(date: date, bpm: bpm)
        restingHeartRate = sample
        heartRate = Self.merged(heartRate, [sample], key: \.date)
        save()
    }

    /// Relevé batterie daté, historique plafonné à 240 entrées.
    func recordBattery(_ level: Int) {
        batteryHistory.append(BatterySample(date: Date(), level: level))
        if batteryHistory.count > 240 {
            batteryHistory.removeFirst(batteryHistory.count - 240)
        }
        save()
    }

    /// Fin de sommeil la plus récente : marqueur `end` (kind 11) si
    /// présent, sinon dernier segment de sommeil des ~14 dernières heures.
    func lastSleepEnd() -> Date? {
        if let last = sleep.filter({ $0.kind == 11 }).map(\.date).max() {
            return last
        }
        let nightStart = Calendar.current.date(byAdding: .hour, value: -14, to: Date()) ?? .distantPast
        return sleep.filter { $0.date > nightStart }.map(\.date).max()
    }

    /// False if the history is not on disk: the watch must keep its records.
    @discardableResult
    private func save() -> Bool {
        if !loaded { loaded = load() }
        guard loaded, let fileURL else { return false }
        let archive = Archive(
            steps: steps, sleep: sleep, heartRate: heartRate,
            restingHeartRate: restingHeartRate, battery: batteryHistory,
            lastSync: lastSync, fullStores: fullStores,
            fullStoreSeenAt: fullStoreSeenAt, memory: memory
        )
        do {
            try JSONEncoder().encode(archive).write(to: fileURL, options: .atomic)
            return true
        } catch {
            log.add(.error, "Activity history not saved: \(error.localizedDescription)")
            return false
        }
    }
}
