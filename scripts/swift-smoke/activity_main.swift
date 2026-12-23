import Foundation

/// Smoke test of the activity sync against an imitated watch: a store is
/// cleared only once every record it holds is saved on the iPhone.
/// Compiled with all the non-UI files, no Bluetooth involved.
@MainActor
final class ImitatedWatch: ActivitySource {
    var isReady = true
    var counts: [WatchStore: Int] = [.steps: 0, .sleep: 0, .heartRate: 0]
    var cleared: [WatchStore] = []
    /// Index that never arrives, as when a frame is lost on the way.
    var lostIndex: Int?
    /// Runs while a store is being read.
    var duringStream: (() -> Void)?
    var journal: [String] = []

    func recordCounts() async throws -> [WatchStore: Int] { counts }

    func fetch(_ store: WatchStore, count: Int) async throws -> ZeTimeBluetoothManager.ActivityDump {
        journal.append("read \(store.rawValue)")
        duringStream?()
        var dump = ZeTimeBluetoothManager.ActivityDump()
        for i in 1...count where i != lostIndex {
            let time = WatchDateTime(year: 2026, month: 12, day: UInt8(1 + i / 1440), hour: UInt8(i / 60 % 24), minute: UInt8(i % 60), second: 0)
            switch store {
            case .steps: dump.steps.append(StepRecord(index: UInt16(i), time: time, steps: 10, calories: 1, distanceM: 7, activeMin: 1))
            case .sleep: dump.sleep.append(SleepRecord(index: UInt16(i), time: time, kind: .light))
            case .heartRate: dump.heartRate.append(HeartRateRecord(index: UInt16(i), time: time, bpm: 60))
            }
        }
        return dump
    }

    /// Says OK to a clear and keeps everything.
    var ignoresClear = false

    func clear(_ store: WatchStore) async throws {
        cleared.append(store)
        if !ignoresClear { counts[store] = 0 }
    }

    func batteryLevel() async -> Int? { 80 }
}

@main
struct ActivitySmoke {
    @MainActor
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("openaguja-activity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "openaguja.activity-smoke.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let log = LogStore(fileURL: nil)
        func store(_ name: String) -> ActivityStore {
            ActivityStore(log: log, fileURL: dir.appendingPathComponent(name), defaults: defaults)
        }

        // 1. Everything read and saved: the watch is cleared, full or not.
        var watch = ImitatedWatch()
        watch.counts = [.steps: 409, .sleep: 12, .heartRate: 1024]
        var activity = store("a.json")
        precondition(activity.deleteAfterSync, "clearing is on by default")
        precondition(defaults.object(forKey: "activity.deleteAfterSync") == nil, "the default is not a choice of the user")
        activity.beforeStream = { watch.journal.append("mode") }
        await activity.sync(from: watch)
        precondition(watch.cleared == [.steps, .sleep, .heartRate], "\(watch.cleared)")
        precondition(activity.fullStores.isEmpty && activity.lastError == nil && !activity.syncing)
        precondition(watch.journal == ["mode", "read steps", "mode", "read sleep", "mode", "read heartRate"], "\(watch.journal)")
        precondition(activity.memory?.counts == [.steps: 0, .sleep: 0, .heartRate: 0] && activity.memory?.emptiedAt != nil)
        let saved = store("a.json")
        precondition(saved.memory == activity.memory, "the proof is kept")
        precondition(saved.steps.count == 409 && saved.sleep.count == 12 && saved.heartRate.count == 1024, "all of it on disk")
        await activity.sync(from: watch)
        precondition(watch.journal.count == 6 && watch.cleared.count == 3, "an empty store is neither read nor cleared")
        precondition(store("a.json").heartRate.count == 1024, "the history outlives the clear")
        print("1. full stores saved, then cleared")

        // 2. A frame lost on the way: only that store keeps its records.
        watch = ImitatedWatch()
        watch.counts = [.steps: 5, .sleep: 0, .heartRate: 5]
        watch.lostIndex = 3
        activity = store("b.json")
        await activity.sync(from: watch)
        precondition(watch.cleared.isEmpty && activity.heartRate.count == 4, "a hole in the records forbids the clear")
        watch.lostIndex = nil
        await activity.sync(from: watch)
        precondition(watch.cleared == [.steps, .heartRate] && activity.heartRate.count == 5)
        print("2. lost frame: records left on the watch")

        // 3. A record added during the stream is not lost.
        watch = ImitatedWatch()
        watch.counts = [.steps: 0, .sleep: 0, .heartRate: 20]
        watch.duringStream = { watch.counts[.heartRate] = 21 }
        activity = store("c.json")
        await activity.sync(from: watch)
        precondition(watch.cleared.isEmpty && activity.heartRate.count == 20)
        await activity.sync(from: watch)
        precondition(watch.cleared == [.heartRate] && activity.heartRate.count == 21)
        print("3. new record during the sync: cleared the next time")

        // 4. Nothing is cleared if the iPhone cannot save.
        watch = ImitatedWatch()
        watch.counts[.steps] = 409
        activity = store("missing-folder/d.json")
        await activity.sync(from: watch)
        precondition(watch.cleared.isEmpty && activity.fullStores == [.steps], "no save, no clear")
        print("4. save failed: records left on the watch")

        // 5. Turned off: nothing is cleared, and the full store is reported,
        //    after a restart of the app too.
        watch = ImitatedWatch()
        watch.counts = [.steps: 409, .sleep: 1023, .heartRate: 1024]
        activity = store("e.json")
        activity.deleteAfterSync = false
        await activity.sync(from: watch)
        precondition(watch.cleared.isEmpty && activity.fullStores == [.steps, .heartRate], "\(activity.fullStores)")
        activity = store("e.json")
        precondition(!activity.deleteAfterSync && activity.fullStores == [.steps, .heartRate], "the choice and the warning are kept")
        activity.deleteAfterSync = true
        await activity.sync(from: watch)
        precondition(watch.cleared.count == 3 && activity.fullStores.isEmpty)
        print("5. clearing turned off: warning kept until cleared")

        // 6. History there but not readable yet: it is neither replaced nor
        //    is the watch cleared, then both are joined.
        let locked = dir.appendingPathComponent("a.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        activity = store("a.json")
        watch = ImitatedWatch()
        watch.counts[.sleep] = 30
        await activity.sync(from: watch)
        precondition(watch.cleared.isEmpty && activity.heartRate.isEmpty, "an unreadable history forbids the clear")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        await activity.sync(from: watch)
        precondition(watch.cleared == [.sleep] && activity.heartRate.count == 1024 && activity.sleep.count == 30)
        precondition(store("a.json").heartRate.count == 1024 && store("a.json").sleep.count == 30)
        print("6. history not readable yet: joined later, never replaced")

        // 7. A damaged history is set aside, not overwritten.
        try Data("{ damaged".utf8).write(to: dir.appendingPathComponent("f.json"))
        activity = store("f.json")
        watch = ImitatedWatch()
        watch.counts[.steps] = 3
        await activity.sync(from: watch)
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("f.damaged-") }
        precondition(aside.count == 1 && watch.cleared == [.steps] && store("f.json").steps.count == 3, "\(aside)")
        print("7. damaged history set aside")

        // A clear acknowledged but not done is never shown as emptied.
        watch = ImitatedWatch()
        watch.counts[.steps] = 7
        watch.ignoresClear = true
        activity = store("g.json")
        await activity.sync(from: watch)
        precondition(watch.cleared == [.steps] && activity.memory?.counts[.steps] == 7 && activity.memory?.emptiedAt == nil)
        watch = ImitatedWatch()
        activity = store("f.json")
        print("8. clear not done: not shown as emptied")

        // 9. Watch out of reach: nothing happens.
        watch.isReady = false
        await activity.sync(from: watch)
        precondition(activity.lastError != nil && activity.steps.count == 3)
        print("activity smoke OK")
    }
}
