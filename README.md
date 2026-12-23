# Tachianime

**Tachianime** est une application native iOS de streaming et de gestion d'animés, écrite en Swift et SwiftUI. Tout fonctionne sur l'iPhone ou l'iPad : il n'y a aucun compte à créer, aucun serveur intermédiaire et aucun ordinateur à laisser allumé. Les sources de contenu sont des extensions JavaScript exécutées localement, et les données personnelles restent dans une base SQLite sur l'appareil.

- Cible : **iOS 17.0 et plus**, jusqu'à iOS 26 (effets Liquid Glass natifs avec repli sur les matériaux translucides classiques).
- Langage : Swift 6 (mode linguistique Swift 5) et SwiftUI, avec UIKit uniquement pour le lecteur vidéo et les ponts WebView.
- Projet : [github.com/Kix0u/Tachianime](https://github.com/Kix0u/Tachianime) — licence MIT.

---

## Fonctionnalités

### Bibliothèque

- Grille adaptative de 2 à 4 colonnes ou liste compacte, avec badges d'épisodes non vus, de téléchargements, de source, de favori et d'épingle.
- Catégories personnalisables : création, renommage, suppression, réorganisation, catégorie par défaut.
- Filtres avancés (tous, non vus, téléchargés, en cours, terminés, trackés, favoris, épinglés) et tris multiples (alphabétique, dernier épisode vu, date d'ajout, dernière mise à jour, nombre d'épisodes non vus).
- **Fusion d'animés** : plusieurs fiches provenant de sources différentes sont regroupées en une seule entrée unifiée, avec la possibilité de les séparer à tout moment.
- **Migration en masse** : correspondance automatique des titres entre deux sources, conservation de la progression, des épisodes vus et des liens de tracking.
- **Thème dynamique** : une palette de couleurs est extraite de la pochette pour teinter la fiche de l'animé.

### Extensions, découverte et feed

- Dépôts d'extensions distants (`index.min.json`) ajoutables par URL, avec installation, mise à jour et désinstallation en un geste.
- Runtime embarqué **JavaScriptCore** pour la logique et le scraping, et **WKWebView invisible** pour résoudre les défis navigateur (Cloudflare ou interstitiels) directement sur l'appareil.
- Deux extensions de démonstration fonctionnelles sont incluses : *Open Toon Archive* (films d'animation du domaine public diffusés depuis Internet Archive) et *Blender Open Movies* (catalogue de films d'animation libres, avec plusieurs qualités et un flux HLS).
- Catalogue par source : populaires, derniers ajouts, recherche, filtres dynamiques (listes, texte, cases à cocher, tri-état), pagination.
- **Recherche globale** simultanée sur toutes les extensions, résultats groupés par source.
- **Feed** : dernières sorties de chaque source et recherches sauvegardées, agrégées sur plusieurs sources.
- **Recommandations** : suggestions de la source et recommandations communautaires (AniList, MyAnimeList via Jikan).

### Fiche animé et lecteur vidéo

- Fiche complète : bannière en parallaxe, pochette, synopsis extensible, genres cliquables, statut, studio, année, favori, catégorie, suivi, édition des informations, recommandations.
- Liste des épisodes : tri, filtres (non vus, téléchargés, filler), sélection multiple, marquage vu / non vu en masse, téléchargement individuel ou par lot.
- **Lecteur natif** à double moteur :
  - **AVPlayer** pour la lecture en streaming des flux HLS (`.m3u8`) et les fichiers MP4 / MOV / M4V, avec Picture-in-Picture natif, AirPlay et pistes audio / sous-titres.
  - **MPV (MPVKit / FFmpeg / libass)** pour les conteneurs MKV, WebM, les playlists HLS téléchargées hors-ligne et les sous-titres `.ass` / `.ssa` animés, avec rendu fidèle, choix des pistes et en-têtes HTTP personnalisés.
- Gestes tactiles : glissement vertical gauche (luminosité), glissement vertical droit (volume), glissement horizontal (déplacement avec aperçu), double-tap gauche / droite (± 10 s configurable), appui long (vitesse 2×).
- Vitesse de lecture de 0,25× à 3×, modes d'affichage (Ajuster, Remplir, Zoom), verrouillage des gestes, sélection de la source et de la qualité.
- **AniSkip** intégré : récupération automatique des intervalles d'intro, d'outro et de résumé via l'identifiant MyAnimeList / AniList, bouton « Passer l'intro / l'outro » et saut automatique optionnel.
- Reprise automatique de la position, marquage « Vu » au-delà d'un seuil configurable (85 % par défaut), lecture automatique de l'épisode suivant.
- Contrôles du centre de contrôle iOS, lecture en arrière-plan, maintien de l'écran allumé.

### Trackers, téléchargements, historique et sauvegardes

- **Trackers** : AniList, MyAnimeList, Kitsu, Simkl et Shikimori. Connexion OAuth2 native (`ASWebAuthenticationSession`), jetons stockés dans le trousseau iOS, synchronisation du nombre d'épisodes vus, du statut, du score et des dates.
- **Téléchargements** : file d'attente (2 téléchargements simultanés), pause / reprise, téléchargement des flux HLS (segments, clés AES-128, sous-titres ; assemblés localement hors de la session d'arrière-plan) ou des fichiers directs via `URLSession` en arrière-plan, téléchargement conditionné au Wi-Fi, suppression automatique après visionnage.
- **Historique et statistiques** : historique chronologique avec reprise directe, temps de visionnage total, épisodes vus, animés complétés, répartition par genre, par score et activité mensuelle.
- **Sauvegardes** : export / import local `.json` ou `.zip` (bibliothèque, catégories, épisodes, historique, extensions, dépôts, recherches sauvegardées, liens de tracking, réglages), partage via la feuille iOS, enregistrement compatible iCloud Drive. Les jetons des trackers ne sont jamais exportés.

---

## Architecture

Le code applicatif vit dans un unique module Swift Package, `TachianimeKit`. La cible Xcode générée par XcodeGen n'est qu'une coquille de quelques lignes qui héberge `TachianimeRootView`.

```
TachianimeKit/Sources/TachianimeKit/
├── App/                 TachianimeRootView, RootTabView (5 onglets)
├── Core/
│   ├── App/             AppEnvironment (composition root)
│   ├── Models/          Anime, Episode, VideoSource, TrackerLink, BackupPayload…
│   ├── Settings/        AppSettings (UserDefaults, clés typées, export)
│   ├── Database/        AppDatabase (GRDB / SQLite), migrations, conformances
│   ├── Stores/          LibraryStore (bibliothèque, historique, statistiques, fusion, migration)
│   ├── Extensions/      ExtensionManager, runtime JavaScriptCore, pont HTML SwiftSoup, WKWebView invisible
│   ├── Player/          AVPlayerEngine, MPVPlayerEngine, PlayerViewModel, AniSkipService
│   ├── Services/        Trackers (OAuth2 + clients), Downloads (URLSession + HLS), Backup (JSON/ZIP/iCloud)
│   ├── DesignSystem/    Composants réutilisables, Liquid Glass avec repli iOS 17–25
│   └── Utilities/       Correspondance de titres (migration)
├── Features/            Vues SwiftUI par domaine (Library, Details, Player, Browse, Search,
│                        Extensions, Feed, Downloads, History, Stats, Trackers, Backup, Settings, Artwork)
└── Resources/           Dépôt d'extensions embarqué (index.min.json + 2 scripts JS)
```

Le détail des modules, des flux de données, des tables SQLite et du moteur d'extensions est décrit dans [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

### Moteur d'extensions en bref

Une extension est un fichier JavaScript autonome enregistré via `registerExtension({...})`. Elle expose des fonctions synchrones (`popular`, `latest`, `search`, `details`, `episodes`, `videos`, `recommendations`) et appelle un pont natif synchrone :

| Pont | Rôle |
| --- | --- |
| `http.get` / `http.post` (+ `getJSON`, `postJSON`) | Requêtes HTTP avec en-têtes, redirections et cookies partagés. |
| `html.parse` | Analyse DOM native (SwiftSoup) : `select`, `selectFirst`, `text`, `attr`, `html`… |
| `webview.solve` | Chargement dans une WKWebView invisible et attente de résolution des défis navigateur ; renvoie HTML, URL, cookies et User-Agent. |
| `crypto.*` | MD5, SHA-1, SHA-256, HMAC-SHA256, Base64. |
| `preferences.*` | Stockage clé/valeur persistant propre à l'extension. |
| `utils.*` | Journal, date, résolution d'URL, entités HTML, analyse HLS. |

Chaque extension s'exécute dans son propre `JSContext`, sur une file d'arrière-plan dédiée. Le format complet du dépôt, le schéma des données et chaque fonction sont documentés dans [docs/EXTENSIONS.md](docs/EXTENSIONS.md).

---

## Dépendances

| Dépendance | Rôle | Licence |
| --- | --- | --- |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | Base SQLite locale (bibliothèque, épisodes, historique, réglages d'extensions…). | MIT |
| [MPVKit](https://github.com/mpvkit/MPVKit) | Moteur MPV / FFmpeg / libass pour MKV, WebM et sous-titres ASS. Produit `MPVKit` (LGPL v3). | LGPL v3 |
| [Nuke](https://github.com/kean/Nuke) et NukeUI | Chargement et cache d'images, composant `LazyImage`. | MIT |
| [SwiftSoup](https://github.com/scinfu/SwiftSoup) | Analyse HTML native pour le pont `html.parse`. | MIT |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | Archives de sauvegarde `.zip`. | MIT |

Outils de build : XcodeGen, Xcode, GitHub Actions.

---

## Compilation

Prérequis : macOS avec Xcode 16 ou plus récent (Xcode 26 recommandé pour compiler les effets Liquid Glass), XcodeGen, accès réseau pour les paquets Swift.

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project Tachianime.xcodeproj -scheme Tachianime -resolvePackageDependencies

xcodebuild \
  -project Tachianime.xcodeproj \
  -scheme Tachianime \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

rm -rf Payload Tachianime-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/Tachianime.app Payload/
zip -qry Tachianime-unsigned.ipa Payload
```

Le workflow GitHub Actions [`.github/workflows/build-ios.yml`](.github/workflows/build-ios.yml) exécute exactement ces étapes sur `macos-latest` à chaque `push` sur `main`, à chaque `pull_request` et sur demande (`workflow_dispatch`). Il publie l'artefact **`Tachianime-unsigned-ipa`** contenant **`Tachianime-unsigned.ipa`**, prêt à être installé avec SideStore ou AltStore. Les commandes détaillées, le téléchargement de l'artefact et les étapes d'installation sont dans [docs/BUILD.md](docs/BUILD.md).

---

## Installation sur iPhone (SideStore / AltStore)

L'IPA produit n'est pas signé. Il doit être signé avec un compte Apple par un installateur sur l'appareil :

1. Télécharger `Tachianime-unsigned.ipa` depuis l'artefact du workflow.
2. Ouvrir SideStore ou AltStore, puis « Mes apps » → « + » et choisir le fichier IPA.
3. Saisir l'identifiant Apple demandé ; l'application est signée et installée.
4. Au premier lancement, activer le mode Développeur (Réglages → Confidentialité et sécurité → Mode développeur) et approuver le certificat de développeur si iOS le demande.

Un compte Apple gratuit signe l'application pour 7 jours ; un compte développeur Apple payant prolonge la signature à un an. SideStore et AltStore gèrent eux-mêmes le renouvellement. Consultez [docs/BUILD.md](docs/BUILD.md) pour les variantes et le dépannage.

---

## Trackers : configuration OAuth

Tachianime ne peut pas embarquer d'identifiants OAuth secrets. Pour chaque service, créez votre propre application développeur, puis renseignez ses identifiants dans **Réglages → Trackers → Comptes et synchronisation** :

| Service | URL de redirection à déclarer | Remarques |
| --- | --- | --- |
| AniList | `tachianime://oauth/callback` | Flux implicite : seul le Client ID est nécessaire (AniList → Settings → Developer). |
| MyAnimeList | `tachianime://oauth/callback` | Flux code d'autorisation + PKCE (`plain`) ; Client ID (Client Secret facultatif pour les clients publics PKCE). |
| Kitsu | `tachianime://oauth/callback` | Flux code d'autorisation ; Client ID et Client Secret. Certaines applications Kitsu ne permettent pas ce flux pour les clients publics : l'erreur renvoyée par l'API est alors affichée. |
| Simkl | `tachianime://oauth/callback` | Flux code d'autorisation + PKCE (`S256`) ; Client ID. |
| Shikimori | `tachianime://oauth/callback` | Flux code d'autorisation + PKCE (`S256`) ; Client ID et Client Secret. |

Une fois connecté, liez un animé à un tracker depuis sa fiche (**Suivi**), puis activez ou non la synchronisation automatique. Les jetons d'accès et de rafraîchissement, ainsi que les secrets client, sont conservés dans le trousseau iOS (`app.tachianime.trackers`) et ne figurent jamais dans les sauvegardes.

---

## Sauvegardes

**Réglages → Données → Sauvegardes** permet de :

- exporter la bibliothèque, les catégories, les épisodes, l'historique, les extensions installées (code JavaScript compris), les dépôts, les recherches sauvegardées, les liens de tracking et les réglages dans un fichier `.tachibackup.json` ou une archive `.tachibackup.zip` (contenant `backup.json`, `manifest.json` et `extensions/*.js`) ;
- partager ce fichier via la feuille iOS (Fichiers, iCloud Drive, AirDrop…) ;
- importer une sauvegarde depuis l'application Fichiers, avec remplacement des données et rechargement immédiat de tous les écrans ;
- enregistrer et restaurer des sauvegardes dans iCloud Drive lorsque le conteneur iCloud est disponible (sinon, l'export via la feuille de partage vers iCloud Drive reste possible sans entitlement).

---

## Structure du dépôt

```
.
├── Tachianime/                  Coquille de l'app (TachianimeApp.swift, Assets.xcassets)
├── TachianimeKit/               Swift Package : tout le code et les ressources
│   ├── Package.swift
│   └── Sources/TachianimeKit/   App, Core, Features, Resources
├── docs/
│   ├── ARCHITECTURE.md          Modules, flux, base de données, lecteur, services
│   ├── BUILD.md                 Compilation locale, CI, installation
│   ├── CONTRACTS.md             Contrats internes de conception (référence historique)
│   └── EXTENSIONS.md            Guide complet des extensions JavaScript
├── tools/validate_repo.py       Vérifications statiques du dépôt
├── project.yml                  Définition XcodeGen
├── .github/workflows/build-ios.yml
├── LICENSE
└── README.md
```

---

## Mentions légales

Tachianime est un outil de lecture et de gestion de bibliothèque. L'application ne fournit, n'héberge et ne distribue aucun contenu vidéo : les catalogues et flux proviennent exclusivement des extensions et des sites tiers que vous choisissez d'utiliser. Vous êtes responsable du respect des lois applicables, des droits d'auteur et des conditions d'utilisation des sources que vous consultez. Les extensions de démonstration ne référencent que des œuvres du domaine public ou des films libres.

Le projet est distribué sous licence MIT (voir [LICENSE](LICENSE)).
