import Foundation

/// Mode contextuel de routage : un profil nommé (importé, voir
/// `Profile.swift`) applique une combinaison de cibles et d'effets de
/// bord à toutes les actions de la montre. Les modes sont des données
/// persistées en `router.modes` (JSON) — aucun mode n'est codé en dur ;
/// l'utilisateur importe un profil (Réglages → Profil) ou partage le
/// sien. Le mode actif est mémorisé par son `id` ; toute retouche
/// manuelle repasse en « personnalisé ».
struct RouteMode: Codable, Identifiable, Hashable {
    var id: String
    var label: String
    /// Nom de symbole SF Symbol affiché dans l'UI.
    var symbol: String
    /// Cibles par id d'action ; les actions absentes de la table gardent
    /// leur cible par défaut (`ActionRouter.defaultTarget`).
    var targets: [String: ActionRouter.Target] = [:]
    var bindings = Bindings()
    /// What each button does in this mode, in plain words: gesture id
    /// (`gestures`) → text. Shown in the app, and sent to the watch when
    /// the mode changes (`ActionRouter.reminderDue`).
    var labels: [String: String] = [:]
    /// Other ways to choose this mode from the watch (`ModeQuestion`).
    var choices: [ExtraChoice] = []

    /// A choice that also sends an action to the webhook, such as
    /// "Leaving": close the house, then this mode.
    struct ExtraChoice: Codable, Hashable {
        var label: String
        var webhook: String
    }

    /// Gestures `labels` can describe, in display order: the numbers of
    /// the six-button page, then the physical buttons.
    static let gestures: [(id: String, name: String)] = (1...6).map { ("\($0)", "\($0)") } + [
        ("crown", String(localized: "Crown")),
        ("crown_double", String(localized: "Double click")),
        ("crown_long", String(localized: "Long press")),
        ("top", String(localized: "Top button")),
        ("bottom", String(localized: "Bottom button")),
    ]

    /// Reminder text for the watch. What changes from one mode to another
    /// comes first: the message list of the watch only shows one line.
    /// Commas, not line breaks: the watch draws those as a character.
    func reminder(among modes: [RouteMode]) -> String {
        let others = modes.filter { $0.id != id && !$0.labels.isEmpty }
        let known = Self.gestures.filter { labels[$0.id] != nil }
        let changing = known.filter { gesture in others.contains { $0.labels[gesture.id] != labels[gesture.id] } }
        let fixed = known.filter { gesture in !changing.contains { $0.id == gesture.id } }
        return (changing + fixed).map { gesture in
            let text = labels[gesture.id] ?? ""
            return gesture.id == gesture.name ? "\(gesture.name) \(text)" : String(localized: "\(gesture.name): \(text)")
        }.joined(separator: ", ")
    }

    init(id: String, label: String, symbol: String,
         targets: [String: ActionRouter.Target] = [:], bindings: Bindings = .init(),
         labels: [String: String] = [:], choices: [ExtraChoice] = []) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.targets = targets
        self.bindings = bindings
        self.labels = labels
        self.choices = choices
    }

    /// `targets` arrive en `{actionId: cible}` — les valeurs sont
    /// validées ici pour nommer les cibles inconnues à l'import.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        symbol = try container.decode(String.self, forKey: .symbol)
        targets = try container.decodeTargetMap(forKey: .targets)
        bindings = try container.decodeIfPresent(Bindings.self, forKey: .bindings) ?? .init()
        labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        choices = try container.decodeIfPresent([ExtraChoice].self, forKey: .choices) ?? []
    }

    /// Effets de bord d'un mode : hooks à l'activation, remap des
    /// boutons physiques (0x2E) et traduction des actions en commandes
    /// daemon propres au mode.
    struct Bindings: Codable, Equatable, Hashable {
        /// Commandes daemon `/cmd/<nom>` exécutées à l'activation, dans l'ordre.
        var onActivate: [String] = []
        /// Commandes daemon à plage horaire, évaluées à l'activation :
        /// la première dont `contains(heure locale)` gagne. `onActivate`
        /// (sans condition) part toujours en plus.
        var onActivateTimed: [TimedCommand] = []
        /// Intervalle de mesure cardio forcé à l'activation (minutes,
        /// nil = inchangé). La montre n'accepte que 5/10/15/30/60.
        var heartRateMinutes: Int? = nil
        /// Opt-in to the sedentary-focus alert while this mode is active.
        /// Detection needs a dense effective HR interval (5/10/15 min) and
        /// a measured resting heart rate; see SedentaryAlertService.
        var sedentaryAlert = false
        /// actionId → nom de commande daemon : quand l'action est routée
        /// « Mac (HTTP local) », c'est ce nom (pas l'actionId) qui part
        /// en `POST /cmd/<nom>` — permet des commandes propres au mode
        /// (`camera` → `dictation` dans un mode, → `mute` dans un autre…).
        var daemonCommands: [String: String] = [:]
        /// actionId → commande daemon envoyée quand la rafale d'événements
        /// se termine (l'écran find-phone se ferme → plus de 0xD2). Sert
        /// aux actions « start/stop » : `find_phone` → `dictation_start`
        /// à l'ouverture, `dictation_stop` à la fermeture.
        var daemonEndCommands: [String: String] = [:]
        /// Bouton physique (ids 0x2E : 1 haut, 2 bas, 3 couronne court,
        /// 4 couronne long) → fonction, poussé sur la montre à
        /// l'activation. Seules les fonctions 4 (musique), 6 (appareil
        /// photo) et 16 (trouver le téléphone) émettent des événements
        /// routables ; les autres agissent localement sur la montre.
        /// Avec un firmware patché seulement : la 20 (`sendEventFunction`)
        /// envoie l'appui sans ouvrir d'écran, la 21 (`openRemoteFunction`)
        /// ouvre la page à six boutons.
        /// JSON : objet à clés texte, ex. `"buttons": {"3": 6, "4": 16}`.
        var buttons: [UInt8: UInt8] = [:]
        /// Les actions musique ignorent la source choisie sur la montre
        /// et passent par MediaRemote (Deezer et autres lecteurs).
        var musicViaNowPlaying = false
        /// L'écran musique de la montre sert de palette de commandes :
        /// les actions musique suivent les cibles du mode et le lecteur
        /// Deezer est ignoré (pas de MediaRemote, pas d'ouverture de
        /// l'app sur l'iPhone). Prime sur `musicViaNowPlaying`.
        var musicPalette = false

        /// Codable est entièrement manuel (clés de `buttons` texte,
        /// champs vides omis) — la synthèse ne fournit pas CodingKeys.
        enum CodingKeys: String, CodingKey {
            case onActivate, onActivateTimed, heartRateMinutes, sedentaryAlert
            case daemonCommands, daemonEndCommands, buttons, musicViaNowPlaying, musicPalette
        }

        init() {}

        init(onActivate: [String] = [], onActivateTimed: [TimedCommand] = [],
             heartRateMinutes: Int? = nil, sedentaryAlert: Bool = false,
             daemonCommands: [String: String] = [:],
             daemonEndCommands: [String: String] = [:], buttons: [UInt8: UInt8] = [:],
             musicViaNowPlaying: Bool = false, musicPalette: Bool = false) {
            self.onActivate = onActivate
            self.onActivateTimed = onActivateTimed
            self.heartRateMinutes = heartRateMinutes
            self.sedentaryAlert = sedentaryAlert
            self.daemonCommands = daemonCommands
            self.daemonEndCommands = daemonEndCommands
            self.buttons = buttons
            self.musicViaNowPlaying = musicViaNowPlaying
            self.musicPalette = musicPalette
        }

        /// Tous les champs sont optionnels à la lecture : un JSON de
        /// bindings partiel garde les valeurs par défaut pour le reste.
        /// `buttons` exige des clés numériques ("3" → bouton 3) — une clé
        /// non numérique fait échouer le décodage en la nommant.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            onActivate = try container.decodeIfPresent([String].self, forKey: .onActivate) ?? []
            onActivateTimed = try container.decodeIfPresent([TimedCommand].self, forKey: .onActivateTimed) ?? []
            heartRateMinutes = try container.decodeIfPresent(Int.self, forKey: .heartRateMinutes)
            sedentaryAlert = try container.decodeIfPresent(Bool.self, forKey: .sedentaryAlert) ?? false
            daemonCommands = try container.decodeIfPresent([String: String].self, forKey: .daemonCommands) ?? [:]
            daemonEndCommands = try container.decodeIfPresent([String: String].self, forKey: .daemonEndCommands) ?? [:]
            if let raw = try container.decodeIfPresent([String: UInt8].self, forKey: .buttons) {
                var map: [UInt8: UInt8] = [:]
                for (key, value) in raw {
                    guard let button = UInt8(key) else {
                        throw DecodingError.dataCorruptedError(
                            forKey: .buttons, in: container,
                            debugDescription: "Invalid button id “\(key)” (expected integer 0-255)"
                        )
                    }
                    map[button] = value
                }
                buttons = map
            } else {
                buttons = [:]
            }
            musicViaNowPlaying = try container.decodeIfPresent(Bool.self, forKey: .musicViaNowPlaying) ?? false
            musicPalette = try container.decodeIfPresent(Bool.self, forKey: .musicPalette) ?? false
        }

        /// N'écrit que les champs non vides : les profils restent lisibles.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if !onActivate.isEmpty { try container.encode(onActivate, forKey: .onActivate) }
            if !onActivateTimed.isEmpty { try container.encode(onActivateTimed, forKey: .onActivateTimed) }
            try container.encodeIfPresent(heartRateMinutes, forKey: .heartRateMinutes)
            if sedentaryAlert { try container.encode(true, forKey: .sedentaryAlert) }
            if !daemonCommands.isEmpty { try container.encode(daemonCommands, forKey: .daemonCommands) }
            if !daemonEndCommands.isEmpty { try container.encode(daemonEndCommands, forKey: .daemonEndCommands) }
            if !buttons.isEmpty {
                let json = Dictionary(uniqueKeysWithValues: buttons.map { (String($0.key), $0.value) })
                try container.encode(json, forKey: .buttons)
            }
            if musicViaNowPlaying { try container.encode(true, forKey: .musicViaNowPlaying) }
            if musicPalette { try container.encode(true, forKey: .musicPalette) }
        }

        /// Première plage horaire contenant `date` (heure locale) —
        /// nil si aucune ne correspond.
        func timedCommand(at date: Date = .now) -> TimedCommand? {
            let hour = Calendar.current.component(.hour, from: date)
            return onActivateTimed.first { $0.contains(hour) }
        }
    }

    /// Commande daemon alternative selon l'heure locale au moment de
    /// l'activation du mode.
    struct TimedCommand: Codable, Equatable, Hashable {
        /// Heure de début inclusive (0-23).
        var from: Int
        /// Heure de fin exclusive ; `to < from` = plage nocturne
        /// (ex. 22→6 couvre 22h-5h59).
        var to: Int
        /// Nom de la commande daemon `/cmd/<nom>`.
        var command: String

        func contains(_ hour: Int) -> Bool {
            to > from ? (hour >= from && hour < to) : (hour >= from || hour < to)
        }
    }

    /// Fonctions de boutons physiques (0x2E) proposées par les profils :
    /// la fonction 6 ouvre l'app caméra sur la montre ET émet 0xD1 ; la
    /// fonction 16 ouvre l'écran trouver-le-téléphone ET émet 0xD2 en
    /// boucle (~1/s tant que l'alerte est active — d'où l'anti-rebond
    /// côté MacDaemonBridge). Vérifié live (2026-11-14).
    static let crownShortCamera: UInt8 = 6
    static let crownLongFindPhone: UInt8 = 16
    static let crownShortMusic: UInt8 = 4
}

/// Où envoyer chaque action de la montre (boutons musique, molette,
/// trouver le téléphone…). Configurable par action, mémorisé localement.
final class ActionRouter: ObservableObject {
    enum Target: String, CaseIterable, Identifiable, Codable {
        /// POST JSON vers l'URL webhook configurée (Réglages → Webhook
        /// HTTP) : corps `{action, value?, text?, timestamp}`.
        case webhook
        /// Lecteur Apple Music du téléphone (MPMusicPlayerController).
        case appleMusic
        /// Alarme sur le téléphone (ignore le mode silencieux, lampe
        /// torche, arrêt auto après 60 s).
        case ringPhone
        /// Photo avec l'appareil de l'iPhone (app au premier plan ; sinon
        /// notification invitant à l'ouvrir).
        case phoneCamera
        /// Raccourci iOS nommé (lancé seulement app au premier plan).
        case shortcut
        /// Micro-daemon HTTP sur le Mac (`openaguja-macd`, même Wi-Fi) :
        /// POST /cmd/<action> avec Bearer — fonctionne app verrouillée.
        case macDaemon
        /// Asks on the watch which mode to use (`ModeQuestion`).
        case chooseMode
        case ignore

        var id: String { rawValue }

        var label: String {
            switch self {
            case .webhook: return String(localized: "Webhook HTTP")
            case .appleMusic: return String(localized: "Apple Music")
            case .ringPhone: return String(localized: "Ring iPhone")
            case .phoneCamera: return "iPhone camera"
            case .shortcut: return "iOS Shortcut"
            case .macDaemon: return String(localized: "Mac (local HTTP)")
            case .chooseMode: return String(localized: "Choose the mode on the watch")
            case .ignore: return String(localized: "Ignore")
            }
        }
    }

    struct WatchActionInfo: Identifiable {
        let id: String
        let label: String
        let symbol: String
        let targets: [Target]
    }

    /// Actions émises par la montre, dans l'ordre d'affichage.
    /// `.macDaemon` est proposé partout : le daemon nomme ses commandes
    /// d'après ces ids (`/cmd/play`, `/cmd/find_phone`…).
    static let actions: [WatchActionInfo] = [
        .init(id: "play", label: String(localized: "Play"), symbol: "play.fill", targets: [.webhook, .appleMusic, .macDaemon, .shortcut, .ignore]),
        .init(id: "pause", label: String(localized: "Pause"), symbol: "pause.fill", targets: [.webhook, .appleMusic, .macDaemon, .shortcut, .ignore]),
        .init(id: "previous", label: String(localized: "Previous"), symbol: "backward.fill", targets: [.webhook, .appleMusic, .macDaemon, .shortcut, .ignore]),
        .init(id: "next", label: String(localized: "Next"), symbol: "forward.fill", targets: [.webhook, .appleMusic, .macDaemon, .shortcut, .ignore]),
        .init(id: "volume_up", label: String(localized: "Volume +"), symbol: "speaker.plus.fill", targets: [.webhook, .macDaemon, .shortcut, .ignore]),
        .init(id: "volume_down", label: String(localized: "Volume −"), symbol: "speaker.minus.fill", targets: [.webhook, .macDaemon, .shortcut, .ignore]),
        .init(id: "find_phone", label: String(localized: "Find phone"), symbol: "iphone.radiowaves.left.and.right", targets: [.ringPhone, .webhook, .macDaemon, .shortcut, .ignore]),
        .init(id: "camera", label: String(localized: "Camera"), symbol: "camera.fill", targets: [.phoneCamera, .webhook, .macDaemon, .shortcut, .ignore]),
        .init(id: "call_rejected", label: String(localized: "Call rejected"), symbol: "phone.down.fill", targets: [.webhook, .macDaemon, .shortcut, .ignore]),
        .init(id: "sos", label: "SOS", symbol: "sos", targets: [.webhook, .ringPhone, .macDaemon, .shortcut, .ignore]),
        .init(id: "quick_reply", label: String(localized: "Quick reply"), symbol: "text.bubble.fill", targets: [.webhook, .macDaemon, .shortcut, .ignore]),
    ] + gestureActions + remoteActions

    /// Boutons 1-6 de l'app « Remote » ajoutée par le patch firmware
    /// communautaire `page4` (0xE8, zetime.artificialred.nl) — une montre
    /// au firmware d'origine ne les émet jamais. Ids `remote_<n>` alignés
    /// sur `watchActionId` côté Rust.
    static let remoteActions: [WatchActionInfo] = (1...6).map { n in
        .init(id: "remote_\(n)", label: String(localized: "Remote button \(n)"),
              symbol: "\(n).circle.fill", targets: [.webhook, .macDaemon, .shortcut, .chooseMode, .ignore])
    }

    /// Fonction 0x2E « envoyer l'appui au téléphone » : n'existe qu'avec le
    /// patch firmware `rawbuttons`, une montre d'origine la refuse.
    static let sendEventFunction: UInt8 = 20

    /// Fonction 0x2E « ouvrir la page à six boutons » (`remoteActions`)
    /// depuis le cadran : n'existe qu'avec un firmware qui réunit les
    /// patchs `rawbuttons` et `page4`, tous les autres la refusent.
    static let openRemoteFunction: UInt8 = 21

    /// Gestes envoyés directement par ce patch (0xE8, n = 0x11-0x15). Les
    /// quatre premiers demandent la fonction 20 sur leur bouton ; le
    /// double-clic est toujours actif. Ids alignés sur `watchActionId`.
    static let gestureActions: [WatchActionInfo] = [
        ("button_top", String(localized: "Top button"), "arrow.up.circle"),
        ("button_bottom", String(localized: "Bottom button"), "arrow.down.circle"),
        ("crown_click", String(localized: "Crown · short press"), "digitalcrown.press"),
        ("crown_long", String(localized: "Crown · long press"), "digitalcrown.horizontal.press"),
        ("crown_double", String(localized: "Crown · double click"), "digitalcrown.press.fill"),
    ].map { .init(id: $0.0, label: $0.1, symbol: $0.2, targets: [.webhook, .macDaemon, .shortcut, .chooseMode, .ignore]) }

    /// Actions que seul un firmware patché peut envoyer.
    static let patchedActionIds = Set((gestureActions + remoteActions).map(\.id))

    @Published private(set) var targets: [String: Target]
    @Published private(set) var shortcuts: [String: String]
    /// Modes de routage importés (profils) — voir `Profile.swift`.
    @Published private(set) var modes: [RouteMode]
    /// Mode contextuel appliqué (nil = cibles personnalisées).
    @Published private(set) var activeMode: RouteMode?
    /// Appelé après chaque `apply(mode:)` — l'app exécute les hooks du
    /// mode (commandes daemon, intervalle cardio, remap des boutons).
    var onActivate: ((RouteMode) -> Void)?
    /// Appelé quand une retouche manuelle fait quitter le mode actif.
    var onDeactivate: (() -> Void)?
    /// Appelé quand un import change les réglages montre du mode actif.
    var onActiveModeEdited: (() -> Void)?
    /// Retour haptique « au poignet » (`WristAnswer`) : réussite, puis
    /// échec ou réponse incertaine. Les motifs sont fixes.
    @Published var hapticOnSuccess: Bool {
        didSet { defaults.set(hapticOnSuccess, forKey: Self.hapticSuccessKey) }
    }
    @Published var hapticOnFailure: Bool {
        didSet { defaults.set(hapticOnFailure, forKey: Self.hapticFailureKey) }
    }
    /// Message on the watch when the mode changes, saying what the buttons
    /// do. Turning it back on starts the count again.
    @Published var remindsButtons: Bool {
        didSet {
            defaults.set(remindsButtons, forKey: Self.remindsKey)
            if remindsButtons { defaults.removeObject(forKey: Self.remindersSentKey) }
        }
    }
    /// Reminders sent for each mode before the buttons count as known.
    static let reminderLimit = 5

    /// Clés UserDefaults — internes pour `Profile.swift` (export/apply).
    static let targetsKey = "router.targets"
    static let shortcutsKey = "router.shortcuts"
    static let modeKey = "router.mode"
    /// Mode dont les réglages montre (boutons, cardio) n'ont pas encore
    /// tous été acceptés par la montre.
    static let pendingWatchKey = "router.modePendingWatch"
    static let modesKey = "router.modes"
    static let hapticSuccessKey = "router.hapticSuccess"
    static let hapticFailureKey = "router.hapticFailure"
    static let remindsKey = "router.remindsButtons"
    static let remindersSentKey = "router.remindersSent"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.targetsKey) as? [String: String] ?? [:]
        targets = saved.compactMapValues(Target.init(rawValue:))
        shortcuts = defaults.dictionary(forKey: Self.shortcutsKey) as? [String: String] ?? [:]
        modes = Self.loadModes(from: defaults)
        hapticOnSuccess = defaults.object(forKey: Self.hapticSuccessKey) as? Bool ?? true
        hapticOnFailure = defaults.object(forKey: Self.hapticFailureKey) as? Bool ?? true
        remindsButtons = defaults.object(forKey: Self.remindsKey) as? Bool ?? true
        activeMode = modes.first { $0.id == defaults.string(forKey: Self.modeKey) }
        // Le mode actif doit refléter sa table : des cibles devenues
        // invalides (ancienne version) retomblent sur les défauts du mode.
        if let activeMode { syncTargets(to: activeMode) }
    }

    /// Relit tout l'état persisté — après l'application d'un profil
    /// importé (`Profile.apply` écrit les clés directement).
    func reload() {
        let previous = activeMode
        let saved = defaults.dictionary(forKey: Self.targetsKey) as? [String: String] ?? [:]
        targets = saved.compactMapValues(Target.init(rawValue:))
        shortcuts = defaults.dictionary(forKey: Self.shortcutsKey) as? [String: String] ?? [:]
        modes = Self.loadModes(from: defaults)
        activeMode = modes.first { $0.id == defaults.string(forKey: Self.modeKey) }
        if let activeMode { syncTargets(to: activeMode) }
        hapticOnSuccess = defaults.object(forKey: Self.hapticSuccessKey) as? Bool ?? true
        hapticOnFailure = defaults.object(forKey: Self.hapticFailureKey) as? Bool ?? true
        guard let previous else { return }
        if let activeMode, activeMode.id == previous.id {
            guard activeMode.bindings.buttons != previous.bindings.buttons
                || activeMode.bindings.heartRateMinutes != previous.bindings.heartRateMinutes
            else { return }
            defaults.set(activeMode.id, forKey: Self.pendingWatchKey)
        }
        onActiveModeEdited?()
    }

    private static func loadModes(from defaults: UserDefaults) -> [RouteMode] {
        guard let data = defaults.data(forKey: modesKey),
              let modes = try? JSONDecoder().decode([RouteMode].self, from: data)
        else { return [] }
        return modes
    }

    /// Cible par défaut : « trouver le téléphone » sonne, l'appareil
    /// photo passe par l'iPhone ; tout le reste part au webhook.
    static func defaultTarget(for id: String) -> Target {
        switch id {
        case "find_phone": return .ringPhone
        case "camera": return .phoneCamera
        // Toujours actif avec le firmware patché : rien tant que
        // l'utilisateur ne l'a pas choisi.
        case "crown_double": return .ignore
        default: return .webhook
        }
    }

    func target(for id: String) -> Target {
        targets[id] ?? Self.defaultTarget(for: id)
    }

    /// Commande daemon à envoyer pour une action routée « Mac (HTTP
    /// local) » : le nom propre au mode si défini, sinon l'actionId.
    func daemonCommand(for id: String) -> String {
        activeMode?.bindings.daemonCommands[id] ?? id
    }

    /// Commande daemon envoyée à la fin d'une rafale d'événements (nil
    /// si l'action n'en déclare pas — ex. find_phone → dictation_stop
    /// quand l'écran se ferme et que les 0xD2 cessent).
    func daemonEndCommand(for id: String) -> String? {
        activeMode?.bindings.daemonEndCommands[id]
    }

    func setTarget(_ target: Target, for id: String) {
        targets[id] = target
        defaults.set(targets.mapValues(\.rawValue), forKey: Self.targetsKey)
        // Retouche manuelle : le mode contextuel ne reflète plus la config.
        let wasActive = activeMode != nil
        activeMode = nil
        defaults.removeObject(forKey: Self.modeKey)
        defaults.removeObject(forKey: Self.pendingWatchKey)
        if wasActive { onDeactivate?() }
    }

    /// Applique un mode contextuel à toutes les actions (cibles de la
    /// table, défauts pour le reste) puis le mémorise.
    func apply(mode: RouteMode) {
        syncTargets(to: mode)
        activeMode = mode
        defaults.set(mode.id, forKey: Self.modeKey)
        defaults.set(mode.id, forKey: Self.pendingWatchKey)
        onActivate?(mode)
    }

    /// Mode actif dont les réglages restent à pousser sur la montre —
    /// activé hors de portée, ou envoi interrompu. Persisté : survit à un
    /// redémarrage de l'app.
    var modePendingOnWatch: RouteMode? {
        guard let activeMode, defaults.string(forKey: Self.pendingWatchKey) == activeMode.id else { return nil }
        return activeMode
    }

    /// La montre a tout accepté pour ce mode (sans effet s'il a changé).
    func markPushedToWatch(_ mode: RouteMode) {
        guard defaults.string(forKey: Self.pendingWatchKey) == mode.id else { return }
        defaults.removeObject(forKey: Self.pendingWatchKey)
    }

    /// Reminders sent for each mode, by text: new labels start from zero.
    private var remindersSent: [String: [String: Int]] {
        get { defaults.dictionary(forKey: Self.remindersSentKey) as? [String: [String: Int]] ?? [:] }
        set { defaults.set(newValue, forKey: Self.remindersSentKey) }
    }

    /// Reminder still to send for this mode, `nil` once it was sent
    /// `reminderLimit` times.
    func reminderDue(for mode: RouteMode) -> String? {
        let text = mode.reminder(among: modes)
        guard remindsButtons, !text.isEmpty else { return nil }
        return remindersSent[mode.id]?[text] ?? 0 < Self.reminderLimit ? text : nil
    }

    func countReminder(_ text: String, for mode: RouteMode) {
        remindersSent[mode.id] = [text: (remindersSent[mode.id]?[text] ?? 0) + 1]
    }

    /// Do-not-disturb hours as the watch applies them, in minutes of the
    /// day: both ends included, may cross midnight.
    static func isQuiet(at now: Int, from start: Int, to end: Int) -> Bool {
        start <= end ? (start...end).contains(now) : now >= start || now <= end
    }

    /// Intervalle cardio à envoyer à la montre, `nil` = rien à changer.
    /// - `modeMinutes` : intervalle imposé par le mode actif.
    /// - `pending` : le mode vient d'être activé ou reste à pousser.
    /// - `usual` : choix habituel de l'utilisateur (profil énergétique).
    /// - `lastSet` : dernier intervalle envoyé par l'app (`nil` = jamais ;
    ///   on ne touche alors pas à un réglage fait ailleurs).
    static func heartRateToSend(modeMinutes: Int?, pending: Bool, usual: Int, lastSet: Int?) -> Int? {
        if let modeMinutes { return pending ? modeMinutes : nil }
        guard let lastSet, lastSet != usual else { return nil }
        return usual
    }

    /// Variante par identifiant (intents, profils) : résout le mode
    /// parmi ceux importés — id inconnu = sans effet.
    func apply(modeId: String) {
        guard let mode = modes.first(where: { $0.id == modeId }) else { return }
        apply(mode: mode)
    }

    /// Remplace la liste des modes (import de profil) : le mode actif
    /// est re-résolu par son id ; les cibles reprennent sa table.
    func setModes(_ modes: [RouteMode]) {
        self.modes = modes
        if let data = try? JSONEncoder().encode(modes) {
            defaults.set(data, forKey: Self.modesKey)
        }
        let savedId = defaults.string(forKey: Self.modeKey)
        activeMode = modes.first { $0.id == savedId }
        if activeMode == nil {
            defaults.removeObject(forKey: Self.modeKey)
        } else if let activeMode {
            syncTargets(to: activeMode)
        }
    }

    /// Écrit la table de cibles du mode dans `targets` et la persiste —
    /// sans déclencher les hooks (utilisé à l'init et par `apply`).
    private func syncTargets(to mode: RouteMode) {
        for action in Self.actions {
            // The button that changes mode does so in every mode, unless
            // a mode gives it another use.
            let choosesMode = modes.contains { $0.targets[action.id] == .chooseMode }
            targets[action.id] = mode.targets[action.id] ?? (choosesMode ? .chooseMode : Self.defaultTarget(for: action.id))
        }
        defaults.set(targets.mapValues(\.rawValue), forKey: Self.targetsKey)
    }

    func shortcut(for id: String) -> String {
        shortcuts[id] ?? ""
    }

    func setShortcut(_ name: String, for id: String) {
        shortcuts[id] = name
        defaults.set(shortcuts, forKey: Self.shortcutsKey)
    }

    /// Préréglage : boutons musique → Apple Music (le reste → webhook).
    func useAppleMusicForMedia() {
        for id in ["play", "pause", "previous", "next"] {
            setTarget(.appleMusic, for: id)
        }
    }

    func useWebhookForAll() {
        for action in Self.actions where action.targets.contains(.webhook) {
            setTarget(.webhook, for: action.id)
        }
    }

    /// URL `shortcuts://` d'un raccourci nommé, si configuré.
    func shortcutURL(for id: String) -> URL? {
        let name = shortcut(for: id).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        var components = URLComponents(string: "shortcuts://run-shortcut")
        components?.queryItems = [URLQueryItem(name: "name", value: name)]
        return components?.url
    }
}

/// Décode `{actionId: "target"}` en `[String: ActionRouter.Target]` —
/// les valeurs inconnues font échouer le décodage en les nommant.
extension KeyedDecodingContainer {
    func decodeTargetMap(forKey key: Key) throws -> [String: ActionRouter.Target] {
        guard let raw = try decodeIfPresent([String: String].self, forKey: key) else { return [:] }
        var map: [String: ActionRouter.Target] = [:]
        var unknown = Set<String>()
        for (action, value) in raw {
            if let target = ActionRouter.Target(rawValue: value) {
                map[action] = target
            } else {
                unknown.insert(value)
            }
        }
        if !unknown.isEmpty {
            throw ProfileError.unknownTargets(unknown.sorted())
        }
        return map
    }
}
