import UIKit
import UserNotifications
import OpenAgujaCore

/// Le CBCentralManager est créé ici et pas dans la scène SwiftUI : sur une
/// relance en arrière-plan (BLE state restoration), iOS peut appeler
/// didFinishLaunchingWithOptions sans jamais instancier de scène.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Instance active : avec @UIApplicationDelegateAdaptor,
    /// `UIApplication.shared.delegate` est un proxy SwiftUI (Raccourcis).
    private(set) static weak var shared: AppDelegate?

    let log = LogStore()
    lazy var bridge = WebhookBridge(log: log)
    /// Micro-daemon HTTP du Mac (même Wi-Fi) — cible « Mac (HTTP local) ».
    lazy var macd = MacDaemonBridge(log: log)
    let router = ActionRouter()
    lazy var weather = WeatherService(log: log)
    lazy var activity = ActivityStore(log: log)
    let settings = WatchSettingsModel()
    let music = MusicController()
    let calls = CallMonitor()
    let volume = SystemVolume()
    /// Actions iPhone locales (caméra, alarme « trouver le téléphone »).
    let phone = PhoneActions()
    let calendar = CalendarSync()
    /// Cardio à la demande : FCR matinale + session sport via
    /// `SetHeartRateInterval` (les sauts 0x1A sont des no-op sur A2.0.55,
    /// voir issue #17).
    lazy var heartRate = HeartRateService(watch: bluetooth, activity: activity, settings: settings, log: log)
    /// Sedentary-focus detector: evaluates the activity archive right after
    /// syncs and sends the walk invitation straight to the watch.
    lazy var sedentary = SedentaryAlertService(activity: activity, watch: bluetooth, log: log)

    private(set) lazy var bluetooth = ZeTimeBluetoothManager(log: log)
    /// Télémétrie brute → `telemetryUploadURL` du webhook (file persistée
    /// + renvoi au retour réseau ; même config/jeton que WebhookBridge).
    lazy var telemetryUploader = TelemetryUploader(
        log: log,
        config: { [weak self] in self?.bridge.config ?? WebhookConfig() },
        token: { Keychain.token() }
    )
    /// Traduit trames BLE + signaux de lien en TelemetryEvent JSON.
    lazy var telemetry = TelemetryService(uploader: telemetryUploader, log: log)
    /// Synthèses quotidiennes lues depuis `telemetryHistoryURL` du
    /// webhook (graphes dans Réglages → Webhook HTTP → Historique ;
    /// même config/jeton que l'uploader).
    lazy var telemetryHistory = TelemetryHistoryStore(
        config: { [weak self] in self?.bridge.config ?? WebhookConfig() },
        token: { Keychain.token() }
    )
    private lazy var buzzer = WristBuzzer(
        isReady: { [weak self] in self?.bluetooth.isReady ?? false },
        setMotor: { [weak self] in self?.bluetooth.findWatch(start: $0) }
    )
    private var weatherTimer: Timer?
    private var activityTimer: Timer?

    /// Foreground cadence at which the activity sync freshness is checked.
    /// The sedentary mode itself decides how stale a sync may be; this timer
    /// only creates opportunities while iOS lets the app run.
    private static let activityCheckInterval: TimeInterval = 5 * 60

    /// Délai sans rotation avant d'envoyer l'événement volume (webhook
    /// ou daemon Mac) — les crans de la molette sont regroupés.
    private static let volumeDebounce: TimeInterval = 1.5
    private var volumeWork: DispatchWorkItem?
    private var volumeSteps = 0

    /// Activity sync when the last one is older than the pace of the energy
    /// profile. A mode that opts in to the sedentary alert tightens that
    /// budget so its 90-minute window is evaluated close to the facts.
    /// On connection, and when the app opens: the watch can stay connected
    /// for days, and four are enough to fill its memory.
    @MainActor
    private func syncActivityIfStale() async {
        let energyAge = EnergyProfile.current.autoSyncAge
        let maxAge = router.activeMode?.bindings.sedentaryAlert == true
            ? min(energyAge, SedentaryAlertService.syncAgeWhenEnabled)
            : energyAge
        guard bluetooth.isReady,
              Date().timeIntervalSince(activity.lastSync ?? .distantPast) > maxAge
        else { return }
        await activity.sync(from: bluetooth)
        await evaluateSedentaryAlert()
    }

    /// Effective HR sampling is the mode override when there is one, else
    /// the energy profile. The service itself decides whether it is dense
    /// enough and whether the last sync makes the archive trustworthy.
    @MainActor
    private func evaluateSedentaryAlert() async {
        guard let mode = router.activeMode, mode.bindings.sedentaryAlert else { return }
        let sampling = mode.bindings.heartRateMinutes ?? Int(EnergyProfile.current.heartRateMinutes)
        await sedentary.evaluate(mode: mode, samplingMinutes: sampling)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Self.shared = self
        // Force la création du manager avant toute scène (l'adaptateur appelle
        // cette méthode avant la première scène).
        wire()
        // Notifications locales : rappel « ouvrir l'app » quand la montre
        // demande une photo en arrière-plan (capture impossible hors
        // premier plan).
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        return true
    }

    private func wire() {
        bluetooth.actionHandler = { [weak self] id, action in
            self?.route(id, action: action)
        }
        bluetooth.musicSourceHandler = { [weak self] source in
            self?.musicSourceChanged(source)
        }
        // Retour haptique « au poignet » : vibration de la montre après
        // chaque résultat d'action routée vers le webhook ou le daemon.
        bridge.onSendResult = { [weak self] answer in
            self?.wristHaptic(answer)
        }
        bridge.onWatchMessage = { [weak self] message in
            self?.sendWatchMessage(message)
        }
        macd.onSendResult = { [weak self] answer in
            self?.wristHaptic(answer)
        }
        // Activation d'un mode contextuel : hooks daemon, intervalle
        // cardio et remap des boutons physiques sur la montre.
        router.onActivate = { [weak self] mode in
            self?.activateMode(mode)
        }
        router.onDeactivate = { [weak self] in
            Task { @MainActor in await self?.syncModeToWatch() }
        }
        router.onActiveModeEdited = { [weak self] in
            Task { @MainActor in
                await self?.syncModeToWatch()
                await self?.evaluateSedentaryAlert()
            }
        }
        // A mode change waits for the stream under way, not the whole sync.
        activity.beforeStream = { [weak self] in await self?.modePush?.value }
        bluetooth.onReady = { [weak self] in
            // Reconnexion : la file d'attente repart (critère « renvoi à la
            // reconnexion ») puis les synchros métier.
            Task { @MainActor in self?.telemetry.flush() }
            self?.buzzer.connectionReady()
            self?.connectionReady()
        }
        Task { @MainActor in telemetry.attach(watch: bluetooth) }
        // Retour premier plan / entrée arrière-plan : vidange + sauvegarde
        // immédiate de la file (la suspension peut survenir juste après).
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.telemetry.flush()
                await self?.syncActivityIfStale()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.telemetryUploader.persist() }
        }
        music.onChange = { [weak self] playing, title in
            guard let self, self.router.target(for: "play") == .appleMusic else { return }
            self.bluetooth.updateMusic(playing: playing, title: title)
        }
        calls.onIncoming = { [weak self] in
            self?.bluetooth.sendIncomingCall(caller: "Incoming call")
        }
        calls.onEnded = { [weak self] in
            self?.bluetooth.sendCallEnded()
        }
        weatherTimer = Timer.scheduledTimer(withTimeInterval: WeatherService.maxAge, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in await self.weather.refresh(sendTo: self.bluetooth) }
        }
        activityTimer = Timer.scheduledTimer(withTimeInterval: Self.activityCheckInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in await self.syncActivityIfStale() }
        }
        activityTimer?.tolerance = 60
    }

    /// Action de la montre → cible choisie dans l'onglet Boutons. Les
    /// actions musique dépendent d'abord du lecteur choisi sur la montre :
    /// Deezer est piloté directement, les autres lecteurs suivent
    /// l'onglet Boutons.
    private func route(_ id: String, action: WatchAction? = nil) {
        // Texte résolu d'une réponse rapide (preset/emoji/contenu) —
        // forwardé dans le payload des cibles qui l'acceptent.
        var replyText: String?
        if case let .quickReply(_, text, _, _, _, _, _, _) = action, !text.isEmpty {
            replyText = text
        }
        if case let .quickReply(_, text, crc, _, sender, _, _, _) = action, sender == ModeQuestion.title {
            chooseMode(text: text, crc: crc)
            return
        }
        let mode = router.activeMode
        // Mode « palette » : l'écran musique est une palette de commandes,
        // la source Deezer/NowPlaying est ignorée au profit des cibles.
        let palette = mode?.bindings.musicPalette == true
        if !palette, ZeTimeBluetoothManager.musicActionIds.contains(id),
           bluetooth.musicSource.id == "deezer" || mode?.bindings.musicViaNowPlaying == true
        {
            controlNowPlaying(id)
            return
        }
        switch router.target(for: id) {
        case .webhook where id == "volume_up" || id == "volume_down":
            debounceVolume(step: id == "volume_up" ? 1 : -1) { [weak self] actionId, value in
                self?.bridge.send(actionId: actionId, value: value)
            }
        case .macDaemon where id == "volume_up" || id == "volume_down":
            debounceVolume(step: id == "volume_up" ? 1 : -1) { [weak self] actionId, value in
                guard let self else { return }
                self.macd.send(command: self.router.daemonCommand(for: actionId), value: value)
            }
        case .webhook:
            bridge.send(actionId: id, text: replyText)
        case .macDaemon:
            // Firmware patché : une trame par appui, rien à dédoublonner.
            macd.send(command: router.daemonCommand(for: id), text: replyText,
                      coalesce: !ActionRouter.patchedActionIds.contains(id))
            // find_phone routé « Mac (daemon) » n'est qu'un porteur
            // d'événements : l'écran find-phone de la montre pulse en
            // boucle — on coupe le moteur une fois la commande partie.
            if id == "find_phone" {
                silenceWatchAlert()
            }
            scheduleBurstEnd(for: id)
        case .appleMusic:
            music.handle(id)
        case .ringPhone:
            phone.startAlarm()
        case .phoneCamera:
            phone.shoot()
        case .shortcut:
            guard let url = router.shortcutURL(for: id) else {
                log.add(.error, "No shortcut configured for \(id)")
                return
            }
            // iOS n'ouvre une URL que pour une app au premier plan.
            if UIApplication.shared.applicationState == .active {
                UIApplication.shared.open(url)
            } else {
                log.add(.error, "Shortcut “\(router.shortcut(for: id))” skipped: app in background")
            }
        case .chooseMode:
            Task { @MainActor in await askMode() }
        case .ignore:
            break
        }
    }

    private var askingMode = false

    /// Asks on the watch which mode to use; the reply goes through
    /// `route`. Two short buzzes when the question cannot be shown.
    ///
    /// Each read takes the watch about a second, so once the modes are
    /// known to be among its replies the question leaves first and the
    /// checks follow. They come first in do-not-disturb hours.
    @MainActor
    private func askMode() async {
        guard !askingMode else { return }
        askingMode = true
        defer { askingMode = false }
        let choices = ModeQuestion.choices(among: router.modes)
        guard !choices.isEmpty else {
            log.add(.error, "No mode to choose from: import a profile first")
            wristHaptic(.no)
            return
        }
        let labels = choices.map(\.label)
        let defaults = UserDefaults.standard
        let askFirst = defaults.stringArray(forKey: ModeQuestion.readyKey) == labels && !bluetooth.lastKnownQuiet()
        if askFirst { sendModeQuestion() }
        guard await bluetooth.visibleMessageKind(among: [.sms]) != nil else {
            log.add(.info, "Mode question skipped: the watch hides text messages (do not disturb, or category off)")
            wristHaptic(.no)
            return
        }
        do {
            try await bluetooth.ensureQuickReplies(labels)
            defaults.set(labels, forKey: ModeQuestion.readyKey)
        } catch {
            // The question is already on screen: the next one checks first.
            defaults.removeObject(forKey: ModeQuestion.readyKey)
            log.add(.error, "Mode question: \(error.localizedDescription)")
            if !askFirst { wristHaptic(.no) }
            return
        }
        if !askFirst { sendModeQuestion() }
    }

    private func sendModeQuestion() {
        let now = router.activeMode?.label ?? String(localized: "none")
        // Only text messages offer replies.
        bluetooth.sendNotification(kind: .sms, title: ModeQuestion.title, body: String(localized: "Current mode: \(now)"))
    }

    /// Reply to the mode question. The mode already active is left alone:
    /// its Mac commands do not run twice.
    private func chooseMode(text: String, crc: UInt16?) {
        guard let choice = ModeQuestion.choices(among: router.modes)
            .first(where: { $0.label == text || quickReplyCrc(text: $0.label) == crc })
        else {
            log.add(.error, "Mode question: “\(text)” is not a mode")
            wristHaptic(.no)
            return
        }
        // The webhook and the Mac answer with their own buzz.
        var answered = false
        if let action = choice.webhook {
            bridge.send(actionId: action)
            answered = true
        }
        if router.activeMode?.id != choice.mode.id {
            let bindings = choice.mode.bindings
            answered = answered || !bindings.onActivate.isEmpty || bindings.timedCommand() != nil
            router.apply(mode: choice.mode)
        }
        if !answered { wristHaptic(.yes) }
    }

    /// Activation d'un mode contextuel : exécute ses hooks — commandes
    /// daemon (dans l'ordre), puis boutons et cardio sur la montre.
    private func activateMode(_ mode: RouteMode) {
        let bindings = mode.bindings
        log.add(.info, "Mode “\(mode.label)” activated")
        for command in bindings.onActivate {
            macd.send(command: command)
        }
        if let timed = bindings.timedCommand() {
            log.add(.info, "Timed command “\(timed.command)” (mode \(mode.label))")
            macd.send(command: timed.command)
        }
        Task { @MainActor in
            await syncModeToWatch()
            await evaluateSedentaryAlert()
        }
    }

    private var modePush: Task<Void, Never>?
    private var syncModeAgain = false

    /// Aligne la montre sur le mode actif : boutons et cardio. Appelé à
    /// l'activation, à la sortie d'un mode et à chaque connexion — un mode
    /// choisi hors de portée est donc poussé au retour de la montre. Un
    /// seul passage à la fois ; un changement en cours de route relance.
    @MainActor
    private func syncModeToWatch() async {
        guard modePush == nil else { syncModeAgain = true; return }
        let push = Task { @MainActor in
            repeat { await pushMode() } while syncModeAgain
            // Right after the last check, so that no change slips in between.
            modePush = nil
        }
        modePush = push
        await push.value
    }

    @MainActor
    private func pushMode() async {
        syncModeAgain = false
        guard bluetooth.isReady else { return }
        let pending = router.modePendingOnWatch
        var accepted = true
        if let pending { accepted = await pushModeButtons(pending) }
        guard !syncModeAgain else { return }
        if await !syncHeartRate(pending: pending != nil) { accepted = false }
        if let pending, accepted, router.activeMode?.id == pending.id {
            router.markPushedToWatch(pending)
            await remindButtons(of: pending)
        }
    }

    /// Tells the wearer what the buttons do now, once the watch has them.
    /// Neither sent nor counted when the watch would hide it.
    @MainActor
    private func remindButtons(of mode: RouteMode) async {
        guard let text = router.reminderDue(for: mode) else { return }
        guard let kind = await bluetooth.visibleMessageKind() else {
            log.add(.info, "Button reminder skipped: the watch hides messages (do not disturb, or categories off)")
            return
        }
        guard router.activeMode?.id == mode.id else { return }
        bluetooth.sendNotification(kind: kind, title: String(localized: "Mode \(mode.label)"), body: text)
        router.countReminder(text, for: mode)
    }

    /// Cardio du mode actif, ou retour au profil énergétique quand le
    /// mode n'en impose pas. Faux si la montre a refusé.
    @MainActor
    private func syncHeartRate(pending: Bool) async -> Bool {
        let mode = router.activeMode
        guard let minutes = ActionRouter.heartRateToSend(
            modeMinutes: mode?.bindings.heartRateMinutes,
            pending: pending,
            usual: Int(EnergyProfile.current.heartRateMinutes),
            lastSet: settings.lastSetHeartRateInterval
        ) else { return true }
        let label = mode?.bindings.heartRateMinutes != nil
            ? String(localized: "Cardio \(minutes) min (mode \(mode?.label ?? ""))")
            : String(localized: "Energy profile")
        return await heartRate.setInterval(minutes, label: label)
    }

    /// Pousse sur la montre les fonctions de boutons du mode — ne touche
    /// que les entrées définies et différentes de la table courante.
    /// Faux si un envoi a échoué.
    @MainActor
    private func pushModeButtons(_ mode: RouteMode) async -> Bool {
        let desired = mode.bindings.buttons
        guard !desired.isEmpty else { return true }
        let current = Dictionary(
            bluetooth.buttonFunctions.map { ($0.button, $0.function) },
            uniquingKeysWith: { $1 }
        )
        var accepted = true
        for (button, function) in desired.sorted(by: { $0.key < $1.key }) where current[button] != function {
            // Mode changé entre-temps : le passage suivant s'en charge.
            guard router.activeMode?.id == mode.id else { break }
            do {
                try await bluetooth.perform(
                    .setButtonFunction(button: button, function: function),
                    label: String(localized: "Mode \(mode.label): \(WatchButtonTables.buttonLabel(button))")
                )
            } catch where WatchButtonTables.isMissingPatch(error, function: function) {
                // Reste à pousser, une fois par connexion : la montre peut
                // recevoir le firmware patché plus tard.
                accepted = false
                log.add(.error, "Remap mode \(mode.label), \(WatchButtonTables.buttonLabel(button)) : \(WatchButtonTables.missingPatchMessage)")
            } catch {
                accepted = false
                log.add(.error, "Remap mode \(mode.label) : \(error.localizedDescription)")
            }
        }
        await bluetooth.refreshButtonFunctions()
        return accepted
    }

    /// Lecteur Deezer choisi sur la montre : ouvre l'app (premier plan
    /// seulement, iOS l'interdit sinon).
    private func musicSourceChanged(_ source: ZeTimeBluetoothManager.MusicSource) {
        // En mode palette, Deezer n'est qu'un libellé d'écran : ni app à
        // ouvrir, ni volume absolu à synchroniser.
        if source.id == "deezer", router.activeMode?.bindings.musicPalette != true {
            phone.openPlayer(source.id)
            // La molette part du volume réel de l'iPhone.
            volume.prepare()
            bluetooth.setMusicVolumeOnNextRequest(UInt8((volume.level * 100).rounded()))
        }
    }

    /// Commande envoyée à l'app en cours de lecture (Deezer) via
    /// MediaRemote ; la molette règle le volume système de l'iPhone sur le
    /// niveau absolu envoyé par la montre (0…100).
    private func controlNowPlaying(_ id: String) {
        if ["volume", "volume_up", "volume_down"].contains(id) {
            let level = bluetooth.musicVolume
            if volume.set(Float(level) / 100) {
                log.add(.info, "Deezer : volume \(level) %")
            } else {
                log.add(.error, "Deezer: volume \(level)% failed (system slider not found)")
            }
            return
        }
        guard let command = NowPlaying.command(for: id) else {
            log.add(.info, "Deezer : \(id) non pris en charge")
            return
        }
        if NowPlaying.send(command) {
            log.add(.info, "Deezer: \(id) sent")
        } else {
            log.add(.error, "Deezer: \(id) refused by iOS (MediaRemote \(NowPlaying.isAvailable ? "available" : "absent"))")
        }
    }

    /// Aperçu « Volume 60 % » sur la montre ; la direction nette et le
    /// niveau final partent en une requête quand la molette s'arrête.
    /// `send` reçoit l'id final (volume_up/down) et le niveau absolu.
    private func debounceVolume(step: Int, send: @escaping (String, Int?) -> Void) {
        volumeSteps += step
        let level = bluetooth.musicVolume
        bluetooth.updateMusic(playing: bluetooth.musicPlaying, title: String(localized: "Volume \(level) %"))
        volumeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let steps = self.volumeSteps
            self.volumeSteps = 0
            self.bluetooth.updateMusic(playing: self.bluetooth.musicPlaying, title: self.bluetooth.musicSource.name)
            guard steps != 0 else { return }
            self.log.add(.info, "Volume \(level)% (\(steps > 0 ? "+" : "")\(steps) step(s) batched)")
            send(steps > 0 ? "volume_up" : "volume_down", Int(level))
        }
        volumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.volumeDebounce, execute: work)
    }

    /// Fin de rafale : chaque événement d'une action « start/stop »
    /// replanifie le tir — la commande de fin (ex. dictation_stop)
    /// ne part que si plus rien n'arrive depuis `burstSilence`, c.-à-d.
    /// quand l'écran find-phone de la montre est refermé.
    /// La montre émet les 0xD2 toutes les ~2 s (jitter jusqu'à ~2.6 s
    /// mesuré live) tant que l'écran find-phone est ouvert — la
    /// fermeture réelle ne se détecte qu'après plusieurs intervalles
    /// manqués ; 5 s ≈ 2 cadences pleines.
    private static let burstSilence: TimeInterval = 5
    private var burstEndTimers: [String: DispatchWorkItem] = [:]

    private func scheduleBurstEnd(for id: String) {
        guard let command = router.daemonEndCommand(for: id) else { return }
        burstEndTimers[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.burstEndTimers[id] = nil
            self?.macd.send(command: command)
        }
        burstEndTimers[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.burstSilence, execute: work)
    }

    /// find_phone → daemon : `findDevice stop` éteint la vibration de
    /// l'écran find-phone ~3 s après le premier événement (la montre
    /// ré-émet 0xD2 en boucle tant que l'écran reste ouvert — une seule
    /// planification par rafale, garde de 8 s).
    private var lastAlertSilence = Date.distantPast
    private func silenceWatchAlert() {
        guard Date().timeIntervalSince(lastAlertSilence) > 8 else { return }
        lastAlertSilence = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.bluetooth.findWatch(start: false)
        }
    }

    /// Affiche le texte explicitement demandé par le webhook. La catégorie
    /// visible est choisie comme pour le rappel des boutons : si la montre
    /// masque tous les messages (ne pas déranger, catégories coupées), le
    /// texte n'est pas envoyé pour rien.
    private func sendWatchMessage(_ message: WatchMessage) {
        Task { @MainActor in
            var backgroundTask = UIBackgroundTaskIdentifier.invalid
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "watch-message") {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
            }
            defer {
                if backgroundTask != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                }
            }
            guard bluetooth.isReady else {
                log.add(.info, "Watch message skipped: watch disconnected")
                return
            }
            guard let kind = await bluetooth.visibleMessageKind() else {
                log.add(.info, "Watch message skipped: the watch hides messages (do not disturb, or categories off)")
                return
            }
            bluetooth.sendNotification(kind: kind, title: message.title, body: message.body)
        }
    }

    /// Répond au poignet : 1 courte = oui, 2 courtes = non, 1 longue = je
    /// ne sais pas (`WristAnswer`), selon les réglages de l'onglet Routage.
    private func wristHaptic(_ answer: WristAnswer) {
        guard answer == .yes ? router.hapticOnSuccess : router.hapticOnFailure else { return }
        buzzer.play(answer)
    }

    /// À chaque connexion : météo et synchro d'activité si périmées.
    private func connectionReady() {
        Task { @MainActor in
            // Bind QR une seule fois après un appairage explicite.
            if bluetooth.pendingQrBind {
                await bluetooth.completeQrBind()
            }
            await syncModeToWatch()
            if weather.enabled {
                if weather.isStale {
                    await weather.refresh(sendTo: bluetooth)
                } else {
                    await weather.resend(to: bluetooth)
                }
            }
            await syncActivityIfStale()
            // Sortie d'une éventuelle session cardio restée active (BLE
            // coupé en cours de séance), complétion d'une FCR interrompue
            // par une suspension, puis FCR matinale si dormi récemment.
            await heartRate.recover()
            await heartRate.checkPendingFCR()
            await heartRate.checkRestingMeasurement()
            // Synchro échelonnée (modèle Android SyncCoordinator) :
            // réglages relus au plus une fois par 24 h.
            if Date().timeIntervalSince(settings.loadedAt ?? .distantPast) > 24 * 3600 {
                await settings.load(from: bluetooth)
            }
        }
    }
}
