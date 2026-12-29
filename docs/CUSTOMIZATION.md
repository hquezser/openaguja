# Customization levels

OpenAguja is generic by design: no personal URLs, names or device ids
live in the tracked source. Everything below is opt-in, from "configure
in the app" to "build your own".

## Level 0 — in the app (no code)

Everything configurable from the iOS app (menu names below are the
French ones; the app follows the language of the phone):

- **Webhook HTTP** (Réglages → Webhook HTTP): action URL, optional
  Bearer token (Keychain), custom headers, telemetry upload/history
  URLs — see [integrations/webhook.md](integrations/webhook.md).
- **Routing modes** (Boutons/Routage): per-action targets — webhook,
  Apple Music, Mac daemon, Shortcut, ring iPhone, phone camera, ignore —
  plus timed commands, heart-rate interval, daemon commands, crown
  button bindings. Modes are data (`RouteMode`), persisted in
  UserDefaults; **no built-in modes ship in code**.
- **Sedentary-focus alert**: a mode binding `"sedentaryAlert": true`
  opts in. While that mode is active, the app tightens activity syncs
  and, after a fresh complete sync, sends a discreet “Walk break?”
  message when no positive step record covers the last 90 minutes and
  the median recent heart rate (at least three measurements) is 5 bpm
  or more above the measured resting heart rate. It needs an effective
  heart-rate interval of 5/10/15 minutes and a resting-HR measurement,
  and of course step counting on the watch (activity tracking not
  disabled); alerts are at most one per 90 minutes and are skipped when
  the watch would hide messages. If the step memory was full, the
  detector waits 90 minutes after it is cleared rather than mistake
  dropped records for a lack of steps. iOS background limits make this
  best-effort, not a guaranteed timer.
- **Button reminder**: a mode of a profile can say what its buttons do,
  in plain words, with `labels`. Keys: `1` to `6` (six-button page),
  `crown`, `crown_double`, `crown_long`, `top`, `bottom`. The app lists
  them under the active mode. The watch gets them as a message the first
  five times each mode is chosen, what differs from the other modes
  first; not during do-not-disturb, when the watch would hide it.
- **Mode chosen on the watch**: route a Remote button (or a gesture of
  the `rawbuttons` patch) to `chooseMode`. The watch gets a text message,
  and replying to it with the name of a mode switches to that mode. A
  button set to `chooseMode` in one mode keeps that use in every mode that
  does not give it another one. The
  names are added first in the quick replies of the watch, next to its
  six built-in phrases; yours are never removed. A mode can add entries
  with `"choices": [{"label": "Leaving", "webhook": "remote_6"}]`: the
  action goes to the webhook, then the mode changes. During
  do-not-disturb, or with text messages off, the watch buzzes twice.
- **Profiles** (Réglages → Profil): export/import the whole
  configuration (webhook URLs/headers/name, macd URL, routing, modes)
  as JSON — tokens are never exported. See
  `contrib/profiles/example.json`.
- Weather city, Apple Music, incoming-call display, camera screen,
  quick replies, alarms, calendar push, watch settings.

## Level 1 — integrations

- **Webhook**: any HTTP endpoint receiving watch actions + telemetry —
  [integrations/webhook.md](integrations/webhook.md) (+ a minimal
  stdlib-only Python receiver in `contrib/receiver-python/`). Replies
  control the result buzz and can explicitly add a `watch_message` on
  the watch.
- **iOS Shortcuts**: App Intents ("Envoyer une notification à la
  montre", "Faire vibrer la montre", mode de routage…) let other apps
  and personal automations reach the watch.
- **openaguja-macd**: tiny HTTP daemon on your Mac turning watch
  actions into local shell commands —
  [integrations/macd.md](integrations/macd.md).

## Level 2 — your own build

- `ios/Config/Local.xcconfig`: your `DEVELOPMENT_TEAM` +
  `PRODUCT_BUNDLE_IDENTIFIER` (free Apple ID works; the bundle id must
  be unique to you). See `Local.xcconfig.example`.
- `scripts/build-ios.sh` builds + installs nothing; `scripts/
  deploy-ios.sh` rebuilds and installs on your paired iPhone.
- Free Apple ID: the provisioning profile expires after **7 days** —
  automate a daily re-sign with launchd using
  `contrib/launchd/deploy.plist.template` (fill `__LABEL__`, `__REPO__`,
  `__LOG__`).

## Level 3 — CLI / protocol library

The `openaguja` CLI (`cargo run --features cli --bin openaguja --`)
and the `openaguja` Rust library (`protocol`, `telemetry`) expose the
whole safe command set: settings, alarms, quick replies, activity sync,
watchface upload, DFU. See `--help` and `docs/PROTOCOL.md`.
`openaguja-ffi` generates the UniFFI bindings the iOS app uses.

## Level 4 — lab

[openaguja-lab](https://github.com/hquezser/openaguja-lab), a separate
repository: tools for the menu icons and the boot logo, and the source of
firmware patches that send button presses straight to the phone. A bad
firmware can leave the watch dead: read its guides first.

## The personal-overlay pattern

Keep your private configuration **outside** the repo, in a separate
directory (its own git repo if you like). A typical overlay contains:

- `Local.xcconfig` → symlinked to `ios/Config/Local.xcconfig` (signing
  + bundle id)
- `profile.json` → imported once via Réglages → Profil → Importer
- macd `config.toml` → `~/.config/openaguja-macd/`
- launchd plist(s) for scheduled deploys / the daemon
- `AGENTS.local.md` → symlinked to the repo root; private operational
  notes for AI agents (gitignored here)
- an `install.sh` that creates those symlinks
- private docs (recovery notes, firmware assets) that must never be
  committed to the public repo
