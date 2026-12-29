import type { DocPage } from './types';

export const programFr: DocPage = { sections: [
  { kind: 'intro', label: 'À VOUS DE JOUER', title: 'Programmer la montre', text: 'Chaque geste de la montre peut lancer une action de votre choix, et la montre peut vous répondre. Voici tout ce qui se règle, du simple menu de l’app jusqu’au firmware.' },
  { kind: 'columns', toc: [
    { href: '#principe', label: '01 · Le principe' }, { href: '#gestes', label: '02 · Les gestes' },
    { href: '#cibles', label: '03 · Les cibles' }, { href: '#modes', label: '04 · Les modes' },
    { href: '#choisir', label: '05 · Changer de mode' }, { href: '#repondre', label: '06 · Faire répondre' },
    { href: '#raccourcis', label: '07 · Raccourcis iOS' }, { href: '#donnees', label: '08 · Vos données' },
    { href: '#apparence', label: '09 · L’apparence' }, { href: '#code', label: '10 · CLI et firmware' },
    { href: '#limites', label: '11 · Les limites' },
  ], blocks: [
    { type: 'h2', id: 'principe', text: '01. Le principe' },
    { type: 'p', text: 'Un **geste** sur la montre arrive sur l’iPhone. L’app regarde le **mode** actif et envoie l’action à une **cible** : votre serveur, votre Mac ou le téléphone. La réponse revient au poignet sous forme de vibration.' },
    { type: 'p', text: 'Tout se règle dans l’app, ou dans un fichier de profil JSON à importer depuis Réglages → Profil.' },
    { type: 'notice', text: 'Les passages marqués « firmware modifié » demandent de changer le code de la montre. C’est risqué et facultatif : tout le reste fonctionne avec le firmware d’origine.' },

    { type: 'h2', id: 'gestes', text: '02. Les gestes' },
    { type: 'p', text: '**Avec le firmware d’origine :**' },
    { type: 'list', items: [
      'Écran musique : lecture, pause, suivant, précédent, volume.',
      'Appareil photo, après son compte à rebours de trois secondes.',
      'Trouver le téléphone, SOS et appel refusé.',
      'Réponse rapide à un message.',
    ] },
    { type: 'p', text: 'Les boutons physiques peuvent ouvrir directement la musique, l’appareil photo ou « trouver le téléphone ». On obtient ainsi une télécommande sans toucher au firmware.' },
    { type: 'p', text: '**Avec un [firmware modifié](https://github.com/hquezser/openaguja-lab/blob/main/patches/README.md) :**' },
    { type: 'list', items: [
      'Six boutons à l’écran, numérotés de 1 à 6 (`remote_1` à `remote_6`).',
      'Double-clic sur la couronne (`crown_double`), même écran éteint. Il fait aussi bouger les aiguilles.',
      'Boutons du haut et du bas, couronne courte et longue, envoyés sans ouvrir d’écran. Ces quatre gestes n’ont été essayés que dans un émulateur.',
      'Page à six boutons ouverte d’un seul appui depuis le cadran.',
    ] },

    { type: 'h2', id: 'cibles', text: '03. Les cibles' },
    { type: 'list', items: [
      '**Webhook** : une requête JSON vers votre serveur, votre domotique ou un script. Voir le [format](https://github.com/hquezser/openaguja/blob/main/docs/integrations/webhook.md).',
      '**Mac** : n’importe quelle commande, grâce au petit programme [openaguja-macd](https://github.com/hquezser/openaguja/blob/main/docs/integrations/macd.md).',
      '**iPhone** : piloter Apple Music, faire sonner le téléphone, prendre une photo.',
      '**Raccourci iOS** : seulement quand l’app est ouverte à l’écran.',
      '**Choix du mode** : la montre demande quel mode activer.',
    ] },
    { type: 'p', text: 'Côté Mac, une ligne par commande suffit :' },
    { type: 'code', label: 'TOML · ~/.config/openaguja-macd/config.toml', code: '[commands]\nagenda = "open -a Calendar"\nnext = "osascript -e \'tell application \\"Music\\" to next track\'"' },

    { type: 'h2', id: 'modes', text: '04. Les modes' },
    { type: 'p', text: 'Un mode change le rôle des gestes selon le moment : bureau, maison, sport. Il peut aussi lancer des commandes Mac à l’activation, selon l’heure si besoin, et régler les boutons de la montre ou la fréquence de mesure cardiaque (5, 10, 15, 30 ou 60 minutes). Un mode peut enfin activer une invitation discrète à marcher après un long tunnel sans pas.' },
    { type: 'p', text: 'Un profil avec deux modes, pour une montre au firmware modifié :' },
    { type: 'code', label: 'JSON · PROFIL', code: `{
  "version": 1,
  "modes": [
    {
      "id": "desk",
      "label": "Bureau",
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
        "crown_double": "Agenda",
        "1": "Lampe du bureau",
        "6": "Changer de mode"
      }
    },
    {
      "id": "home",
      "label": "Maison",
      "symbol": "house",
      "targets": { "remote_1": "webhook" },
      "labels": { "1": "Lampe du salon", "6": "Changer de mode" },
      "choices": [{ "label": "Je pars", "webhook": "leaving" }]
    }
  ]
}` },
    { type: 'list', items: [
      '`targets` : la cible de chaque geste.',
      '`daemonCommands` : le nom de la commande Mac à lancer.',
      '`buttons` : la fonction d’un bouton physique. Ici, le bouton du haut (`1`) ouvre la page à six boutons (`21`, firmware modifié).',
      '`sedentaryAlert` : l’invitation à marcher après 90 min sans pas, seulement si la cardio au repos est élevée (mesure 5/10/15 min et fréquence de repos requises).',
      '`labels` : le rappel des boutons, affiché dans l’app et envoyé à la montre les cinq premières fois.',
    ] },
    { type: 'notice', text: 'Importer un profil remplace tous vos modes. Exportez d’abord le vôtre : les jetons n’y figurent jamais.' },

    { type: 'h2', id: 'choisir', text: '05. Changer de mode au poignet' },
    { type: 'p', text: 'Donnez la cible `chooseMode` à un geste du firmware modifié. La montre reçoit alors la question « Quel mode ? », et votre réponse active le mode. Un geste réglé ainsi dans un mode garde ce rôle dans les autres, sauf si vous lui en donnez un différent.' },
    { type: 'p', text: '`choices` ajoute des réponses qui lancent aussi une action. Dans l’exemple, « Je pars » envoie `leaving` à votre serveur, puis passe en mode Maison.' },
    { type: 'notice', text: 'Le choix du mode est arrivé après la version 1.2.0. En attendant la prochaine version, il faut compiler l’app depuis les sources.' },

    { type: 'h2', id: 'repondre', text: '06. Faire répondre la montre' },
    { type: 'p', text: 'Chaque action se termine par une vibration :' },
    { type: 'list', items: [
      '**une courte** : oui, ou c’est fait ;',
      '**deux courtes** : non, ou échec ;',
      '**une longue** : on ne sait pas.',
    ] },
    { type: 'p', text: 'Votre serveur peut choisir cette réponse. Un bouton peut donc **poser une question** :' },
    { type: 'code', label: 'HTTP · « LA PORTE DU GARAGE EST-ELLE FERMÉE ? »', code: 'POST /hooks/watch\n{"action": "remote_2", "timestamp": "2026-12-25T21:04:00+01:00"}\n\n200 OK\n{"result": "no"}        → deux vibrations courtes' },
    { type: 'p', text: 'Pour essayer sans rien installer, le dépôt fournit un [petit serveur Python](https://github.com/hquezser/openaguja/blob/main/contrib/receiver-python/receiver.py) qui affiche chaque action reçue.' },

    { type: 'h2', id: 'raccourcis', text: '07. Depuis les Raccourcis iOS' },
    { type: 'p', text: 'Dans l’autre sens, vos automatisations iOS peuvent agir sur la montre :' },
    { type: 'list', items: [
      'envoyer un message ou la météo ;',
      'faire sonner la montre ou régler son heure ;',
      'activer un mode, par exemple en arrivant au bureau ;',
      'lire la batterie ou mesurer la fréquence cardiaque.',
    ] },

    { type: 'h2', id: 'donnees', text: '08. Vos données' },
    { type: 'p', text: 'Pas, sommeil, fréquence cardiaque, batterie et appuis peuvent partir en JSON vers une adresse à vous. De quoi construire vos tableaux de bord ou vos alertes. Sans adresse configurée, vos données de santé restent sur le téléphone.' },
    { type: 'code', label: 'JSON · TÉLÉMÉTRIE', code: '{"timestamp": 1730000000, "event_type": "battery", "payload": {"level": 64, "is_charging": null}}' },

    { type: 'h2', id: 'apparence', text: '09. L’apparence' },
    { type: 'list', items: [
      '**Cadrans** : à partir d’une image PNG ou JPEG.',
      '**Icônes du menu et logo de démarrage** : avec les outils d’[openaguja-lab](https://github.com/hquezser/openaguja-lab), à partir de vos propres fichiers.',
    ] },

    { type: 'h2', id: 'code', text: '10. Ligne de commande et firmware' },
    { type: 'p', text: 'L’outil `openaguja` et la bibliothèque Rust pilotent la montre depuis un ordinateur, sans l’iPhone. L’option `--mock` permet d’essayer sans montre :' },
    { type: 'code', label: 'SHELL', code: 'openaguja --mock battery\nopenaguja --mock notify --title "Four" --body "C’est prêt"' },
    { type: 'p', text: 'Pour aller plus loin, [openaguja-lab](https://github.com/hquezser/openaguja-lab/blob/main/patches/README.md) contient les sources des modifications du firmware et leurs tests. Elles s’appuient sur le travail et l’émulateur d’[artificialred.nl](https://zetime.artificialred.nl).' },
    { type: 'notice', text: 'Un mauvais firmware peut laisser la montre éteinte ou la faire redémarrer sans fin. La seule réparation est alors d’ouvrir le boîtier. Vérifiez votre numéro de série et lisez tout le guide avant.' },

    { type: 'h2', id: 'limites', text: '11. Les limites' },
    { type: 'list', items: [
      'L’iPhone doit être à portée, avec l’app lancée : sans lui, un appui du firmware modifié est perdu, pas envoyé plus tard.',
      'Un échange avec la montre prend souvent plus d’une seconde.',
      'Pendant « Ne pas déranger », la montre masque les messages.',
      'Les six boutons affichent des chiffres, pas des images.',
      'Une réponse rapide n’est pas renvoyée dans l’app d’origine du message : iOS ne le permet pas. Elle arrive à la cible que vous avez choisie.',
    ] },
    { type: 'cta', label: 'Guide de personnalisation complet', href: 'https://github.com/hquezser/openaguja/blob/main/docs/CUSTOMIZATION.md' },
  ] },
] };
