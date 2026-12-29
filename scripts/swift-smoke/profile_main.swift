import Foundation

/// Smoke test du modèle de profil : décodage de l'exemple fourni,
/// aller-retour Codable des modes (boutons à clés texte, commandes à
/// plage horaire), refus des cibles inconnues et absence de jeton dans
/// l'export. Compilé avec Profile.swift, IntegrationConfig.swift,
/// ActionRouter.swift et les dépendances minimales (MacDaemonBridge,
/// LogStore, Keychain) — aucun binding FFI requis.
@main
struct ProfileSmoke {
    static func main() throws {
        // 1. L'exemple fourni dans contrib/ décode et se valide.
        //    (#filePath : scripts/swift-smoke/profile_main.swift → racine)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // swift-smoke
            .deletingLastPathComponent()  // scripts
            .deletingLastPathComponent()  // racine du dépôt
        let exampleURL = repoRoot.appendingPathComponent("contrib/profiles/example.json")
        let exampleData = try Data(contentsOf: exampleURL)
        let example = try AppProfile.decode(exampleData)
        assert(example.version == 1, "version du profil exemple")
        assert(example.modes?.count == 2, "deux modes dans l'exemple")
        assert(example.modes?.first?.bindings.sedentaryAlert == true, "le mode Bureau de l'exemple opte pour l'alerte")
        print("1. example.json décodé (\(example.modes?.count ?? 0) modes)")

        // 2. Aller-retour d'un profil complet : boutons {"3":6,"4":16},
        //    commande à plage horaire et table de cibles.
        var mode = RouteMode(
            id: "test", label: "Test", symbol: "flask",
            targets: ["play": .appleMusic, "camera": .macDaemon]
        )
        mode.bindings = RouteMode.Bindings(
            onActivate: ["hello"],
            onActivateTimed: [RouteMode.TimedCommand(from: 22, to: 6, command: "night")],
            heartRateMinutes: 15,
            sedentaryAlert: true,
            daemonCommands: ["camera": "dictation_start"],
            daemonEndCommands: ["find_phone": "dictation_stop"],
            buttons: [3: 6, 4: 16],
            musicViaNowPlaying: true
        )
        let profile = AppProfile(
            webhook: WebhookConfig(name: "Test", actionURL: "https://example.com/hook"),
            macDaemonURL: "http://mac.local:9876",
            routing: AppProfile.Routing(
                targets: ["play": .appleMusic],
                shortcuts: ["sos": "Alerte"],
                hapticOnSuccess: false,
                hapticOnFailure: true,
                hapticPattern: "double"
            ),
            modes: [mode]
        )
        let roundTrip = try AppProfile.decode(try profile.jsonData())
        assert(roundTrip == profile, "round-trip AppProfile")
        assert(roundTrip.modes?.first?.bindings.buttons == [3: 6, 4: 16], "boutons UInt8")
        assert(roundTrip.modes?.first?.bindings.onActivateTimed.first?.command == "night", "timed command")
        assert(roundTrip.modes?.first?.bindings.sedentaryAlert == true, "sedentaryAlert round-trip")
        print("2. round-trip OK (boutons, timed command, cibles)")

        // 3. Le JSON encodé écrit les boutons avec des clés texte :
        //    "buttons":{"3":6… — JSON n'a pas de clés numériques.
        let json = String(decoding: try profile.jsonData(), as: UTF8.self)
        let compact = String(json.filter { !$0.isWhitespace })
        assert(compact.contains("\"buttons\":{\"3\":6"), "clés boutons texte dans le JSON")
        assert(compact.contains("\"sedentaryAlert\":true"), "sedentaryAlert sérialisé seulement quand actif")
        print("3. boutons encodés en clés texte")

        // 4. Une cible inconnue fait échouer le décodage en la nommant.
        let bad = #"{"version":1,"routing":{"targets":{"play":"no_such_target"}}}"#.data(using: .utf8)!
        do {
            _ = try AppProfile.decode(bad)
            fatalError("une cible inconnue aurait dû être refusée")
        } catch {
            assert("\(error)".contains("no_such_target"), "l'erreur nomme la cible : \(error)")
            print("4. cible inconnue refusée : \(error)")
        }

        // 4 bis. Gestes directs routables, et fonctions 20 et 21 dans un mode.
        let gestures = #"{"version":1,"modes":[{"id":"g","label":"G","symbol":"star","targets":{"button_top":"macDaemon","button_bottom":"webhook","crown_click":"ignore","crown_long":"webhook","crown_double":"webhook"},"bindings":{"buttons":{"2":21,"4":20}}}]}"#.data(using: .utf8)!
        let gestureMode = try AppProfile.decode(gestures).modes?.first
        precondition(gestureMode?.bindings.buttons == [2: ActionRouter.openRemoteFunction, 4: ActionRouter.sendEventFunction], "fonctions 20 et 21")
        precondition(gestureMode?.targets.count == 5, "cinq gestes")

        for buttons in [#"{"1":22}"#, #"{"5":20}"#, #"{"0":4}"#] {
            let bad = #"{"version":1,"modes":[{"id":"g","label":"G","symbol":"star","targets":{},"bindings":{"buttons":\#(buttons)}}]}"#
            do {
                _ = try AppProfile.decode(Data(bad.utf8))
                fatalError("bouton refusé attendu : \(buttons)")
            } catch { precondition(error is ProfileError, "\(error)") }
        }

        // 4 ter. Dump mémoire : la lecture couvre tout, dans l'ordre, et une
        //    réponse en retard n'a jamais la longueur attendue.
        for size in Array(1...300) + [0x10000] as [UInt32] {
            for failEvery in [0, 3] {
                var plan = MemoryDumpPlan(start: 0x100, end: 0x100 + size)
                var cursor: UInt32 = 0x100
                var last: UInt32 = 0
                var n = 0
                while cursor < plan.end {
                    let read = plan.next(cursor: cursor)
                    n += 1
                    precondition(read.addr >= plan.start && read.addr <= cursor && read.length <= 0x40
                        && read.addr + read.length > cursor && read.addr + read.length <= plan.end, "\(size) \(read)")
                    if size > 0x40 { precondition(read.length != last, "longueur répétée \(size) \(read)") }
                    last = read.length
                    if failEvery == 0 || n % failEvery != 0 { cursor = read.addr + read.length }
                }
            }
        }
        let reply = Data([0x6F, 0xEE, 0x80, 0x02, 0x00, 0xAA, 0xBB, 0x8F])
        precondition(MemoryDumpPlan.accepts(frame: reply, length: 2) && !MemoryDumpPlan.accepts(frame: reply, length: 3))

        // 5. L'export ne contient jamais de jeton.
        let exported = String(decoding: try AppProfile.export().jsonData(), as: UTF8.self)
        assert(!exported.contains("\"token\""), "export sans jeton")
        print("5. export sans \"token\"")

        // 6. Réponse HTTP → réponse au poignet.
        let answers: [(Int?, [String: Any]?, WristAnswer)] = [
            (200, nil, .yes), (200, ["ok": true], .yes), (204, nil, .yes),
            (200, ["ok": false], .no), (404, ["ok": false], .no),
            (401, nil, .no), (500, nil, .no), (nil, nil, .no),
            (0, nil, .unknown), (202, nil, .unknown), (504, nil, .unknown),
            (200, ["ok": true, "result": "unknown"], .unknown),
            (200, ["ok": true, "result": "no"], .no),
            (200, ["ok": false, "result": "bogus"], .no),
            (504, ["result": "yes"], .unknown),
        ]
        for (status, body, expected) in answers {
            let got = WristAnswer(status: status, body: body)
            precondition(got == expected, "\(String(describing: status)) \(body ?? [:]) → \(got)")
        }

        // 6bis. `watch_message` est un affichage montre explicite : le
        // `message` applicatif reste dans l'app ; seul un 2xx peut faire
        // afficher le texte, normalisé sur une seule ligne.
        let messageCases: [(Int?, [String: Any]?, WatchMessage?)] = [
            (200, ["watch_message": "Porte entrée ouverte"], WatchMessage(title: "Webhook", body: "Porte entrée ouverte")),
            (200, ["ok": false, "watch_message": " Salon \n\nCuisine "], WatchMessage(title: "Webhook", body: "Salon, Cuisine")),
            (200, ["message": "détail applicatif seulement"], nil),
            (200, ["watch_message": "   "], nil),
            (404, ["watch_message": "jamais sur une erreur"], nil),
            (nil, ["watch_message": "rien sans envoi"], nil),
        ]
        for (status, body, expected) in messageCases {
            let got = WatchMessage(status: status, responseBody: body, defaultTitle: "Webhook")
            precondition(got == expected, "\(String(describing: status)) \(body ?? [:]) → \(String(describing: got))")
        }
        precondition(WatchMessage(status: 200, responseBody: ["watch_message": "x"], defaultTitle: "  ")?.title == "OpenAguja")

        // 7. Moteur : toujours arrêté à la fin, y compris réponses
        //    rapprochées et lien coupé pendant la vibration.
        var ready = true
        var motor: [Bool] = []
        let buzzer = WristBuzzer(isReady: { ready }, setMotor: { motor.append($0) })
        func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        buzzer.play(.yes)
        buzzer.play(.unknown) // remplacée par la plus récente
        buzzer.play(.no)
        wait(3.2)
        precondition(motor == [true, false, true, false, true, false], "séquence \(motor)")
        motor = []
        buzzer.play(.yes)
        wait(0.1)
        ready = false
        wait(1.2)
        precondition(motor == [true], "lien coupé \(motor)")
        ready = true
        buzzer.connectionReady()
        buzzer.connectionReady()
        precondition(motor == [true, false], "arrêt rejoué une fois \(motor)")
        print("6-7. réponses au poignet OK")

        // 8. Mode à pousser sur la montre : persistant, oublié une fois
        //    accepté ou le mode quitté.
        let suite = "openaguja-smoke-\(ProcessInfo.processInfo.processIdentifier)"
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let router = ActionRouter(defaults: store)
        var other = mode
        other.id = "other"
        router.setModes([mode, other])
        precondition(router.modePendingOnWatch == nil, "rien à pousser au départ")
        router.apply(mode: mode)
        precondition(ActionRouter(defaults: store).modePendingOnWatch?.id == "test", "survit au redémarrage")
        router.markPushedToWatch(other)
        precondition(router.modePendingOnWatch?.id == "test", "un autre mode ne solde rien")
        router.markPushedToWatch(mode)
        precondition(router.modePendingOnWatch == nil && router.activeMode?.id == "test", "soldé")
        var left = 0
        router.onDeactivate = { left += 1 }
        router.apply(mode: other)
        router.useAppleMusicForMedia()
        precondition(router.modePendingOnWatch == nil && left == 1, "mode quitté une fois : \(left)")

        // 8 bis. Réimporter le mode actif avec d'autres boutons le remet à
        //    pousser ; sans changement, rien.
        router.apply(mode: mode)
        router.markPushedToWatch(mode)
        var edited = 0
        router.onActiveModeEdited = { edited += 1 }
        router.reload()
        precondition(edited == 0 && router.modePendingOnWatch == nil, "import identique")
        var changed = mode
        changed.bindings.buttons[4] = ActionRouter.sendEventFunction
        try AppProfile(modes: [changed, other]).apply(to: store)
        router.reload()
        precondition(edited == 1 && router.modePendingOnWatch?.bindings.buttons[4] == 20, "import modifié")
        precondition(router.target(for: "crown_double") == .ignore && router.target(for: "crown_long") == .webhook, "défauts des gestes")

        // 9. Cardio : imposé par le mode, puis rendu au choix habituel.
        let send = ActionRouter.heartRateToSend
        precondition(send(5, true, 15, 15) == 5, "activation du mode Sport")
        precondition(send(5, false, 15, 5) == nil, "déjà appliqué")
        precondition(send(nil, true, 15, 5) == 15, "mode suivant sans cardio")
        precondition(send(nil, false, 60, 5) == 60, "mode quitté ou reconnexion")
        precondition(send(nil, true, 15, 15) == nil, "rien à rendre")
        precondition(send(nil, true, 15, nil) == nil, "jamais réglé par l'app")
        print("8-9. mode poussé sur la montre, cardio rendu OK")

        // 10. Button reminder: what changes between modes first, five times
        //     per mode, again after new labels or when switched back on.
        let labelled = #"{"version":1,"modes":[{"id":"a","label":"A","symbol":"star","targets":{},"labels":{"6":"Leave","1":"Close","3":"Meet","crown":"Siri"}},{"id":"b","label":"B","symbol":"star","targets":{},"labels":{"1":"Close","3":"TV","6":"Leave"}},{"id":"c","label":"C","symbol":"star","targets":{}}]}"#
        let named = try AppProfile.decode(Data(labelled.utf8)).modes ?? []
        let again = try AppProfile.decode(try AppProfile(modes: named).jsonData()).modes
        precondition(again == named, "labels round trip")
        router.setModes(named)
        let first = router.reminderDue(for: named[0]) ?? ""
        precondition(first.hasPrefix("3 Meet, Crown") && first.hasSuffix("Siri, 1 Close, 6 Leave"), first)
        precondition(router.reminderDue(for: named[1]) == "3 TV, 1 Close, 6 Leave")
        precondition(router.reminderDue(for: named[2]) == nil, "nothing to say without labels")
        for _ in 0..<ActionRouter.reminderLimit {
            precondition(router.reminderDue(for: named[0]) == first, "due until it was sent five times")
            router.countReminder(first, for: named[0])
        }
        precondition(router.reminderDue(for: named[0]) == nil, "then nothing")
        precondition(ActionRouter(defaults: store).reminderDue(for: named[0]) == nil, "still nothing after a restart")
        precondition(router.reminderDue(for: named[1]) != nil, "each mode has its own count")
        var renamed = named[0]
        renamed.labels["6"] = "Away"
        router.setModes([renamed, named[1]])
        precondition(router.reminderDue(for: renamed) != nil, "new labels start again")
        router.setModes(named)
        router.remindsButtons = false
        precondition(router.reminderDue(for: named[1]) == nil && !ActionRouter(defaults: store).remindsButtons, "switched off, and stays off")
        router.remindsButtons = true
        precondition(router.reminderDue(for: named[0]) == first, "switched back on")
        do {
            _ = try AppProfile.decode(Data(labelled.replacingOccurrences(of: #""crown""#, with: #""7""#).utf8))
            fatalError("unknown gesture expected to fail")
        } catch { precondition(error as? ProfileError == .unknownLabels(["a 7"]), "\(error)") }
        // Same windows as tried on the emulated watch, its clock at 23:00.
        for (start, end, quiet) in [(22, 7, true), (12, 14, false), (22, 23, true), (23, 7, true), (8, 8, false)] {
            precondition(ActionRouter.isQuiet(at: 23 * 60, from: start * 60, to: end * 60) == quiet, "\(start)-\(end)")
        }
        print("10. button reminder OK")

        // 11. Mode chosen by replying on the watch.
        let asked = #"{"version":1,"modes":[{"id":"a","label":"Desk","symbol":"star","targets":{"remote_6":"chooseMode"}},{"id":"b","label":"Out","symbol":"star","targets":{},"choices":[{"label":"Leaving","webhook":"remote_6"},{"label":"Desk","webhook":"x"}]}]}"#
        let askable = try AppProfile.decode(Data(asked.utf8)).modes ?? []
        let askedAgain = try AppProfile.decode(try AppProfile(modes: askable).jsonData()).modes
        precondition(askedAgain == askable, "choices round trip")
        let choices = ModeQuestion.choices(among: askable)
        precondition(choices.map(\.label) == ["Desk", "Out", "Leaving"] && choices.map(\.mode.id) == ["a", "b", "b"], "\(choices)")
        precondition(choices.map(\.webhook) == [nil, nil, "remote_6"], "a mode wins over a choice of the same name")
        router.setModes(askable)
        router.apply(mode: askable[1])
        precondition(router.target(for: "remote_6") == .chooseMode, "the mode button works in a mode that says nothing about it")
        precondition(router.target(for: "remote_5") == .webhook, "the others keep their default")
        typealias Edits = ModeQuestion.Edits
        func edits(_ current: [UInt16], _ wanted: [UInt16], _ owned: Set<UInt16> = []) -> Edits? {
            ModeQuestion.edits(current: current, wanted: wanted, owned: owned)
        }
        precondition(edits([], [1, 2]) == Edits(insert: [.init(slot: 1, crc: 1), .init(slot: 2, crc: 2)]))
        precondition(edits([8, 9], [1, 2]) == Edits(insert: [.init(slot: 1, crc: 1), .init(slot: 2, crc: 2)]), "before those of the wearer")
        precondition(edits([9, 2, 1], [1, 2]) == Edits(), "no rewrite for the order")
        precondition(edits([1, 3, 9], [1, 2], [1, 3]) == Edits(delete: [3], insert: [.init(slot: 2, crc: 2)]), "a renamed mode is replaced")
        precondition(edits([1, 3, 9], [1, 2]) == Edits(insert: [.init(slot: 2, crc: 2)]), "a reply of the wearer stays")
        precondition(edits(Array(11...18), [1, 2]) != nil && edits(Array(11...19), [1, 2]) == nil, "never drops a reply")
        print("11. mode question OK")

        // Arguments supplémentaires : chemins de profils à valider
        // (ex. la config personnelle hors dépôt).
        for path in CommandLine.arguments.dropFirst() {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let profile = try AppProfile.decode(data)
            print("profil additionnel OK : \(path) (\(profile.modes?.count ?? 0) modes)")
        }

        print("profile smoke OK")
    }
}
