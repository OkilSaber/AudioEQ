<div align="center">

# AudioEQ

**Égaliseur système, profils par appareil et boost micro pour macOS, dans la barre des menus.**

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF)
![Licence MIT](https://img.shields.io/badge/licence-MIT-blue)
![Sans dépendance](https://img.shields.io/badge/d%C3%A9pendances-aucune-2ea44f)

<img src="docs/menu.png" width="320" alt="Menu de la barre des menus : sortie avec son profil EQ, micro avec son gain">

</div>

Tu branches tes écouteurs : le son bascule dessus et leur EQ se charge. Tu connectes tes AirPods : même chose, avec leur propre profil. Ton micro filaire est trop faible même réglé au maximum dans macOS : AudioEQ lui ajoute jusqu'à +30 dB.

## Fonctionnalités

- **EQ paramétrique sur tout le son du Mac.** Jusqu'à 16 bandes par profil (peak, low/high shelf, passe-bas, passe-haut), préampli avec réglage automatique anti-saturation, limiteur doux en sortie.
- **Un profil par appareil.** Chaque sortie garde son profil. Quand la sortie change, le bon profil se charge tout seul.
- **Bascule automatique.** Un appareil qui se branche ou se connecte devient la sortie et/ou l'entrée par défaut. Réglable appareil par appareil.
- **Boost micro de 0 à +30 dB.** Le micro passe par un micro virtuel, « AudioEQ Mic », que tes apps (Zoom, Discord, Meet…) utilisent comme n'importe quel autre.
- **Import AutoEq.** Les fichiers `ParametricEQ.txt` du projet [AutoEq](https://github.com/jaakkopasanen/AutoEq) s'importent en un clic.
- **Éditeur visuel.** Courbe de réponse en direct, points à glisser, molette pour régler la largeur (Q).
- **Discret.** Aucune icône dans le Dock, lancement à l'ouverture de session en option, clair et sombre.

<p align="center">
  <img src="docs/editeur.png" alt="Éditeur de profil EQ : courbe de réponse et tableau des bandes">
</p>

## Installation

Il faut **macOS 15 ou plus récent** et les outils en ligne de commande de Xcode (Swift 6).

```bash
git clone https://github.com/OkilSaber/AudioEQ.git
```

```bash
cd AudioEQ && ./build.sh
```

```bash
open build/AudioEQ.app
```

`build.sh` compile l'app et le pilote du micro virtuel (universels arm64 + x86_64), puis les signe. Il utilise ton certificat « Apple Development » s'il en trouve un, sinon une signature ad hoc. Tu peux copier `build/AudioEQ.app` dans `/Applications`.

Au premier lancement, macOS demande deux autorisations :

| Autorisation | Pourquoi |
|---|---|
| Enregistrement audio du système | capter le son des apps pour lui appliquer l'EQ |
| Micro | lire ton vrai micro pour le boost |

### Pilote du micro virtuel

Le boost micro a besoin du pilote « AudioEQ Mic ». Pour l'installer, clique sur **Installer le pilote…** dans le menu, ou dans Réglages › Général. macOS demande ton mot de passe administrateur, puis le son se coupe une seconde le temps que Core Audio redémarre. Quand une nouvelle version du pilote est livrée avec l'app, un bouton **Mettre à jour** apparaît au même endroit.

En ligne de commande :

```bash
./install-driver.sh
```

```bash
./uninstall-driver.sh
```

L'EQ des sorties fonctionne **sans** pilote.

## Utilisation

1. Clique sur l'icône dans la barre des menus.
2. **Sortie** : choisis l'appareil, active l'EQ, choisis un profil. « Modifier le profil… » ouvre l'éditeur.
3. **Micro** : monte le curseur de gain. L'entrée par défaut de macOS passe alors sur « AudioEQ Mic », et le boost ne tourne que lorsqu'une app utilise le micro.
4. **Réglages… › Appareils** : un profil et une bascule auto par sortie, un gain et une bascule auto par entrée.

> [!TIP]
> Pour les AirPods, la bascule auto de l'**entrée** est coupée par défaut. Utiliser leur micro fait passer leur son en qualité « appel ». La sortie, elle, bascule normalement.

## Comment ça marche

```
Apps ──► process tap Core Audio (son capté, coupé à la source)
             │
             ▼
        EQ (biquads) ──► préampli ──► limiteur ──► sortie active

Vrai micro ──► gain ──► limiteur ──► « AudioEQ Mic Feed » ══ ring buffer ══► « AudioEQ Mic » ──► tes apps
```

- **EQ des sorties.** Un *process tap* Core Audio (macOS 14.2+) capte le son de toutes les apps et le coupe à la source. Un appareil agrégé privé relie ce tap à la sortie réelle, et l'app y applique l'EQ en temps réel. Aucun pilote n'est nécessaire, et le volume de macOS fonctionne comme d'habitude.
- **Micro virtuel.** Un pilote `AudioServerPlugIn` écrit en C publie deux appareils qui partagent une horloge et un ring buffer : « AudioEQ Mic » (entrée, visible par tes apps) et « AudioEQ Mic Feed » (sortie, cachée). L'app écrit dans le second le micro amplifié, que tes apps lisent dans le premier.
- **Temps réel.** Le thread audio n'alloue jamais de mémoire et ne se bloque jamais : les nouveaux coefficients sont échangés par un `trylock`, et les filtres utilisent des biquads RBJ en double précision.

## Structure du projet

| Dossier | Contenu |
|---|---|
| `Sources/AudioEQCore` | DSP (biquads, processeur, limiteur), modèles, import AutoEq, testés avec `swift test` |
| `Sources/AudioEQ` | Core Audio (appareils, tap, agrégats), état de l'app, interface SwiftUI |
| `Driver/AudioEQMic` | Pilote HAL du micro virtuel |
| `Tests` | Tests unitaires du cœur DSP |

## Dépannage

- **Réglages** : `~/Library/Application Support/AudioEQ/config.json`
- **Logs** :

  ```bash
  /usr/bin/log stream --predicate 'subsystem == "com.audioeq.app"'
  ```

- **Captures d'interface** : `AudioEQ --snapshot <dossier> --demo` rend le menu et les réglages en PNG, avec des appareils fictifs et sans toucher au son.

## Licence

[MIT](LICENSE)
