import type { DocPage } from './types';

export const programEn: DocPage = { sections: [
  { kind: 'intro', label: 'MAKE IT YOURS', title: 'Program the watch', text: 'Every gesture on the watch can start an action you choose, and the watch can answer back. Here is everything you can set, from a menu in the app down to the firmware.' },
  { kind: 'columns', toc: [
    { href: '#basics', label: '01 · The idea' }, { href: '#gestures', label: '02 · Gestures' },
    { href: '#targets', label: '03 · Targets' }, { href: '#modes', label: '04 · Modes' },
    { href: '#switching', label: '05 · Switching modes' }, { href: '#answers', label: '06 · Answers' },
    { href: '#shortcuts', label: '07 · iOS Shortcuts' }, { href: '#data', label: '08 · Your data' },
    { href: '#looks', label: '09 · Looks' }, { href: '#code', label: '10 · CLI and firmware' },
    { href: '#limits', label: '11 · Limits' },
  ], blocks: [
    { type: 'h2', id: 'basics', text: '01. The idea' },
    { type: 'p', text: 'A **gesture** on the watch reaches the iPhone. The app looks at the active **mode** and sends the action to a **target**: your server, your Mac or the phone. The answer comes back to your wrist as a vibration.' },
    { type: 'p', text: 'You set everything in the app, or in a JSON profile file imported from Settings → Profile.' },
    { type: 'notice', text: 'Parts marked “modified firmware” require changing the watch’s code. That is risky and optional: everything else works with the original firmware.' },

    { type: 'h2', id: 'gestures', text: '02. Gestures' },
    { type: 'p', text: '**With the original firmware:**' },
    { type: 'list', items: [
      'Music screen: play, pause, next, previous, volume.',
      'Camera, after its three-second countdown.',
      'Find my phone, SOS and rejected call.',
      'Quick reply to a message.',
    ] },
    { type: 'p', text: 'The physical buttons can open music, the camera or “find my phone” directly. That already makes a remote control without touching the firmware.' },
    { type: 'p', text: '**With a [modified firmware](https://github.com/hquezser/openaguja-lab/blob/main/patches/README.md):**' },
    { type: 'list', items: [
      'Six on-screen buttons, numbered 1 to 6 (`remote_1` to `remote_6`).',
      'Crown double click (`crown_double`), even with the display off. It also moves the hands.',
      'Top and bottom buttons, short and long crown press, sent without opening a screen. These four have only been tried in an emulator.',
      'The six-button page, opened with one press from the watch face.',
    ] },

    { type: 'h2', id: 'targets', text: '03. Targets' },
    { type: 'list', items: [
      '**Webhook**: a JSON request to your server, your home automation or a script. See the [format](https://github.com/hquezser/openaguja/blob/main/docs/integrations/webhook.md).',
      '**Mac**: any command, through the small [openaguja-macd](https://github.com/hquezser/openaguja/blob/main/docs/integrations/macd.md) program.',
      '**iPhone**: control Apple Music, ring the phone, take a picture.',
      '**iOS Shortcut**: only while the app is open on screen.',
      '**Mode choice**: the watch asks which mode to activate.',
    ] },
    { type: 'p', text: 'On the Mac, one line per command is enough:' },
    { type: 'code', label: 'TOML · ~/.config/openaguja-macd/config.toml', code: '[commands]\nagenda = "open -a Calendar"\nnext = "osascript -e \'tell application \\"Music\\" to next track\'"' },

    { type: 'h2', id: 'modes', text: '04. Modes' },
    { type: 'p', text: 'A mode changes what gestures do depending on the moment: desk, home, sport. It can also run Mac commands when activated, by time of day if needed, set the watch buttons and the heart-rate interval (5, 10, 15, 30 or 60 minutes), and suggest a walk after a long no-step tunnel.' },
    { type: 'p', text: 'A profile with two modes, for a watch with the modified firmware:' },
    { type: 'code', label: 'JSON · PROFILE', code: `{
  "version": 1,
  "modes": [
    {
      "id": "desk",
      "label": "Desk",
      "symbol": "desktopcomputer",
      "targets": {
        "crown_double": "macDaemon",
        "remote_1": "webhook",
        "remote_6": "chooseMode"
      },
      "bindings": {
        "daemonCommands": { "crown_double": "agenda" },
        "heartRateMinutes": 15,
        "sedentaryAlert": true,
        "buttons": { "1": 21 }
      },
      "labels": {
        "crown_double": "Calendar",
        "1": "Desk lamp",
        "6": "Change mode"
      }
    },
    {
      "id": "home",
      "label": "Home",
      "symbol": "house",
      "targets": { "remote_1": "webhook" },
      "labels": { "1": "Living room lamp", "6": "Change mode" },
      "choices": [{ "label": "Leaving", "webhook": "leaving" }]
    }
  ]
}` },
    { type: 'list', items: [
      '`targets`: where each gesture goes.',
      '`daemonCommands`: the name of the Mac command to run.',
      '`buttons`: what a physical button does. Here the top button (`1`) opens the six-button page (`21`, modified firmware).',
      '`sedentaryAlert`: the walk invitation after 90 minutes without steps, only when the resting heart rate is elevated (5/10/15-minute measurement and a resting baseline required).',
      '`labels`: the button reminder, shown in the app and sent to the watch the first five times.',
    ] },
    { type: 'notice', text: 'Importing a profile replaces all your modes. Export yours first: tokens are never part of it.' },

    { type: 'h2', id: 'switching', text: '05. Switching modes from the wrist' },
    { type: 'p', text: 'Give a modified-firmware gesture the `chooseMode` target. The watch then gets the question “Which mode?”, and your reply activates the mode. A gesture set this way in one mode keeps that role in the others, unless you give it a different one.' },
    { type: 'p', text: '`choices` adds replies that also start an action. In the example, “Leaving” sends `leaving` to your server, then switches to Home.' },
    { type: 'notice', text: 'Mode choice came after version 1.2.0. Until the next version, you need to build the app from source.' },

    { type: 'h2', id: 'answers', text: '06. Making the watch answer' },
    { type: 'p', text: 'Every action ends with a vibration:' },
    { type: 'list', items: [
      '**one short**: yes, or done;',
      '**two short**: no, or failed;',
      '**one long**: don’t know.',
    ] },
    { type: 'p', text: 'Your server can pick that answer. So a button can **ask a question**:' },
    { type: 'code', label: 'HTTP · “IS THE GARAGE DOOR CLOSED?”', code: 'POST /hooks/watch\n{"action": "remote_2", "timestamp": "2026-12-25T21:04:00+01:00"}\n\n200 OK\n{"result": "no"}        → two short vibrations' },
    { type: 'p', text: 'To try it without installing anything, the repo has a [small Python server](https://github.com/hquezser/openaguja/blob/main/contrib/receiver-python/receiver.py) that prints every action it receives.' },

    { type: 'h2', id: 'shortcuts', text: '07. From iOS Shortcuts' },
    { type: 'p', text: 'The other way round, your iOS automations can act on the watch:' },
    { type: 'list', items: [
      'send a message or the weather;',
      'ring the watch or set its time;',
      'activate a mode, for instance when you get to work;',
      'read the battery or measure your heart rate.',
    ] },

    { type: 'h2', id: 'data', text: '08. Your data' },
    { type: 'p', text: 'Steps, sleep, heart rate, battery and presses can go as JSON to an address of yours, to build your own dashboards or alerts. With no address set, your health data stays on the phone.' },
    { type: 'code', label: 'JSON · TELEMETRY', code: '{"timestamp": 1730000000, "event_type": "battery", "payload": {"level": 64, "is_charging": null}}' },

    { type: 'h2', id: 'looks', text: '09. Looks' },
    { type: 'list', items: [
      '**Watch faces**: from a PNG or JPEG picture.',
      '**Menu icons and boot logo**: with the [openaguja-lab](https://github.com/hquezser/openaguja-lab) tools, from your own files.',
    ] },

    { type: 'h2', id: 'code', text: '10. Command line and firmware' },
    { type: 'p', text: 'The `openaguja` tool and the Rust library drive the watch from a computer, without the iPhone. The `--mock` option lets you try without a watch:' },
    { type: 'code', label: 'SHELL', code: 'openaguja --mock battery\nopenaguja --mock notify --title "Oven" --body "It is ready"' },
    { type: 'p', text: 'To go further, [openaguja-lab](https://github.com/hquezser/openaguja-lab/blob/main/patches/README.md) has the source of the firmware changes and their tests. They build on the work and the emulator of [artificialred.nl](https://zetime.artificialred.nl).' },
    { type: 'notice', text: 'A bad firmware can leave the watch dark or restarting forever. The only repair is then to open the case. Check your serial number and read the whole guide first.' },

    { type: 'h2', id: 'limits', text: '11. Limits' },
    { type: 'list', items: [
      'The iPhone must be in range with the app running: without it, a press from the modified firmware is lost, not sent later.',
      'One exchange with the watch often takes more than a second.',
      'During do-not-disturb, the watch hides messages.',
      'The six buttons show numbers, not pictures.',
      'A quick reply does not go back to the app the message came from: iOS does not allow it. It goes to the target you chose.',
    ] },
    { type: 'cta', label: 'Full customization guide', href: 'https://github.com/hquezser/openaguja/blob/main/docs/CUSTOMIZATION.md' },
  ] },
] };
