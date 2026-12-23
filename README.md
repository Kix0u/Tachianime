# Tachianime

**Tachianime** est une application native iOS de streaming et de gestion d'animés, écrite en Swift et SwiftUI. Tout fonctionne sur l'iPhone ou l'iPad : il n'y a aucun compte à créer, aucun serveur intermédiaire et aucun ordinateur à laisser allumé. Les sources de contenu sont des extensions exécutées localement : des archives APK dont le bytecode Dalvik (`.dex`) est interprété sur l'appareil par un moteur C11/Swift intégré, et des scripts JavaScript pris en charge par JavaScriptCore. Les données personnelles restent dans une base SQLite sur l'appareil.

- Cible : **iOS 17.0 et plus**, jusqu'à iOS 26 (effets Liquid Glass natifs avec repli sur les matériaux translucides classiques).
- Langages : Swift 6 (mode linguistique Swift 5) et SwiftUI pour l'application, C11 pour l'interpréteur Dalvik ; UIKit uniquement pour le lecteur vidéo et les ponts WebView.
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

- Dépôts d'extensions distants (`index.min.json`, format objet ou tableau indexé) ajoutables par URL, avec cache SQLite hors ligne, installation, mise à jour et désinstallation en un geste.
- **Moteur Dalvik embarqué (C11)** : lecture ZIP de l'APK et extraction des `classes.dex` / `classesN.dex`, analyse binaire du format DEX (chaînes, types, prototypes, champs, méthodes, classes, LEB128), interpréteur d'opcodes avec registres virtuels, exceptions, champs statiques, dispatch virtuel / interface / statique et réflexion sur les classes de source.
- **Shims natifs iOS** : `okhttp3` (URLSession, en-têtes, cookies partagés), `org.jsoup` (SwiftSoup), `android.webkit.WebView` (WKWebView invisible pour les défis navigateur), `android.content.SharedPreferences` et `androidx.preference` (préférences SQLite + formulaires SwiftUI générés), JSON (`org.json`, Gson, `kotlinx.serialization`), bibliothèques Kotlin / Java et classes de source.
- **Préférences d'extension** : formulaire SwiftUI dynamique construit depuis l'écran de préférences natif de l'extension et stocké de façon isolée en base.
- Runtime **JavaScriptCore** conservé pour les scripts, avec **WKWebView invisible** pour résoudre les défis navigateur (Cloudflare ou interstitiels) directement sur l'appareil.
- Deux extensions de démonstration JavaScript fonctionnelles sont incluses : *Open Toon Archive* (films d'animation du domaine public diffusés depuis Internet Archive) et *Blender Open Movies* (catalogue de films d'animation libres, avec plusieurs qualités et un flux HLS).
- Catalogue par source : populaires, derniers ajouts, recherche, filtres dynamiques (listes, texte, cases à cocher, tri-état, multi-sélection, tri, en-têtes, séparateurs), pagination.
- **Recherche globale** simultanée sur toutes les extensions, résultats groupés par source.
- **Feed** : dernières sorties de chaque source et recherches sauvegardées, agrégées sur plusieurs sources.
- **Recommandations** : suggestions de la source et recommandations communautaires (AniList, MyAnimeList via Jikan).

### Fiche animé et lecteur vidéo

- Fiche complète : bannière en parallaxe, pochette, synopsis extensible, genres cliquables, statut, studio, année, favori, catégorie, suivi, édition des informations, recommandations.
- Liste des épisodes : tri, filtres (non vus, téléchargés, filler), sélection multiple, marquage vu / non vu en masse, téléchargement individuel ou par lot.
- **Lecteur natif** à double moteur :
  - **AVPlayer** pour la lecture en streaming des flux HLS (`.m3u8`) et les fichiers MP4 / MOV / M4V, avec Picture-in-Picture natif, AirPlay et pistes audio / sous-titres.
  - **MPV (MPVKit / FFmpeg / libass)** pour les conteneurs MKV, WebM, les playlists HLS téléchargées hors-ligne et les sous-titres `.ass` / `.ssa` animés, avec rendu fidèle, choix des pistes et en-têtes HTTP personnalisés.
- Les en-têtes HTTP fournis par les extensions (Référent, User-Agent, cookies) sont transmis aux deux moteurs de lecture.
- Gestes tactiles : glissement vertical gauche (luminosité), glissement vertical droit (volume), glissement horizontal (déplacement avec aperçu), double-tap gauche / droite (± 10 s configurable), appui long (vitesse 2×).
- Vitesse de lecture de 0,25× à 3×, modes d'affichage (Ajuster, Remplir, Zoom), verrouillage des gestes, sélection de la source et de la qualité.
- **AniSkip** intégré : récupération automatique des intervalles d'intro, d'outro et de résumé via l'identifiant MyAnimeList / AniList, bouton « Passer l'intro / l'outro » et saut automatique optionnel.
- Reprise automatique de la position, marquage « Vu » au-delà d'un seuil configurable (85 % par défaut), lecture automatique de l'épisode suivant.
- Contrôles du centre de contrôle iOS, lecture en arrière-plan, maintien de l'écran allumé.

### Trackers, téléchargements, historique et sauvegardes

- **Trackers** : AniList, MyAnimeList, Kitsu, Simkl et Shikimori. Connexion OAuth2 native (`ASWebAuthenticationSession`), jetons stockés dans le trousseau iOS, synchronisation du nombre d'épisodes vus, du statut, du score et des dates.
- **Téléchargements** : file d'attente (2 téléchargements simultanés), pause / reprise, téléchargement des flux HLS (segments, clés AES-128, sous-titres ; assemblés localement hors de la session d'arrière-plan) ou des fichiers directs via `URLSession` en arrière-plan, téléchargement conditionné au Wi-Fi, suppression automatique après visionnage.
- **Historique et statistiques** : historique chronologique avec reprise directe, temps de visionnage total, épisodes vus, animés complétés, répartition par genre, par score et activité mensuelle.
- **Sauvegardes** : export / import local `.json` ou `.zip` (bibliothèque, catégories, épisodes, historique, extensions, dépôts, recherches sauvegardées, liens de tracking, réglages), partage via la feuille iOS, enregistrement compatible iCloud Drive. Les archives `.zip` embarquent aussi les scripts JavaScript et les paquets APK des extensions. Les jetons des trackers ne sont jamais exportés.

---

## Architecture

Le code applicatif vit dans un unique module Swift Package, `TachianimeKit`, accompagné d'une cible C11 interne `CDalvikVM`. La cible Xcode générée par XcodeGen n'est qu'une coquille de quelques lignes qui héberge `TachianimeRootView` et un bridging header C ↔ Swift.

```
TachianimeKit/Sources/
├── CDalvikVM/            Moteur C11 : parseur DEX, VM Dalvik, interpréteur (API publique CDalvikVM.h)
└── TachianimeKit/
    ├── App/             TachianimeRootView, RootTabView (5 onglets)
    ├── Core/
    │   ├── App/         AppEnvironment (composition root)
    │   ├── Models/      Anime, Episode, VideoSource, ExtensionModels, TrackerLink, BackupPayload…
    │   ├── Settings/    AppSettings (UserDefaults, clés typées, export)
    │   ├── Database/    AppDatabase (GRDB / SQLite), migrations v1 et v2, conformances
    │   ├── Stores/      LibraryStore (bibliothèque, historique, statistiques, fusion, migration)
    │   ├── Extensions/  ExtensionManager, façade JS + Dalvik, Dalvik/ (APK, sessions, shims), pont HTML, WKWebView invisible
    │   ├── Player/      AVPlayerEngine, MPVPlayerEngine, PlayerViewModel, AniSkipService
    │   ├── Services/    Trackers (OAuth2 + clients), Downloads (URLSession + HLS), Backup (JSON/ZIP/iCloud)
    │   ├── DesignSystem/ Composants réutilisables, Liquid Glass avec repli iOS 17–25
    │   └── Utilities/   Correspondance de titres (migration)
    ├── Features/        Vues SwiftUI par domaine (Library, Details, Player, Browse, Search,
    │                    Extensions, Feed, More, Downloads, History, Stats, Trackers, Backup, Settings, Artwork)
    └── Resources/       Dépôt d'extensions embarqué (index.min.json + 2 scripts JS)
```

Le détail des modules, des flux de données, des tables SQLite et du moteur d'extensions est décrit dans [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

### Moteur d'extensions en bref

Tachianime prend en charge deux formats d'extensions avec la même interface applicative :

```
URL de dépôt → index.min.json (cache SQLite + repli hors ligne)
  → téléchargement APK → extraction ZIP des classes.dex / classesN.dex
  → analyse DEX → VM Dalvik C11 → shims natifs iOS
  → sources, filtres, préférences → épisodes et flux vidéo → lecteur (AVPlayer / MPV) avec en-têtes HTTP
```

**Moteur Dalvik (APK/DEX)**

- L'archive APK est lue avec ZIPFoundation ; seuls les fichiers `classes.dex` et `classesN.dex` sont extraits et chargés dans la VM C11 (`TachianimeKit/Sources/CDalvikVM`).
- La VM découvre la fabrique de sources (`createSources`) ou la classe concrète dérivant de la classe de base des sources, indexe les méthodes et signatures DEX, puis exécute les hooks de catalogue : populaires, derniers ajouts, recherche, fiche, liste des épisodes, liste des vidéos, filtres et écran de préférences.
- Chaque extension APK possède sa propre session et sa propre file série : la VM n'est jamais partagée entre threads et les appels réseau ou WebView ne bloquent jamais le thread principal.
- Les réponses et objets sont convertis en modèles Swift (`ExtensionMetadata`, `FilterDefinition`, `ExtensionPreferenceField`, `AnimeDTO`, `EpisodeDTO`, `VideoSource`). Les filtres alimentent la feuille de filtres existante et les préférences un formulaire SwiftUI dédié.

| Paquet / classe émulé | Implémentation native |
| --- | --- |
| `okhttp3.*` (`OkHttpClient`, `Request`, `Response`, `Headers`, `FormBody`) | `URLSession`, en-têtes et `HTTPCookieStorage` partagés. |
| `org.jsoup.*` (`Jsoup`, `Document`, `Element`, `Elements`) | SwiftSoup. |
| `android.webkit.WebView` / `WebViewClient` | WKWebView invisible, exécution JavaScript et résolution des défis navigateur. |
| `android.content.SharedPreferences`, `androidx.preference.*` | Préférences SQLite isolées par extension et formulaires SwiftUI générés. |
| `org.json`, Gson, `kotlinx.serialization` (arbres JSON) | `JSONSerialization` / `Codable`. |
| `java.*`, `kotlin.*`, collections, `java.util.*` | Bibliothèques Swift natives (chaînes, nombres, dates, listes, ensembles, cartes, flux, coursoutines de base). |
| Classes de source (`AnimeSource`, `AnimeHttpSource`, `ParsedAnimeHttpSource`, `ConfigurableAnimeSource`) | Hôte Dalvik : requêtes par défaut, filtres, préférences, extraction HTML et vidéos. |

Limites assumées du moteur Dalvik : pas de ramasse-miettes (les objets vivent jusqu'à la destruction de la session), profondeur d'appel bornée, sources suspendant réellement une coroutine haut niveau signalées par une erreur explicite, décodage générique typé `kotlinx.serialization` non pris en charge (les arbres JSON le sont), `ResponseBody.byteStream` / `source` et `URL.openConnection` non émulés. Le paquet provient de l'index du dépôt et les sources sont découvertes dans les DEX.

**Moteur JavaScript (JavaScriptCore)**

Une extension JavaScript est un fichier autonome enregistré via `registerExtension({...})`. Elle expose les mêmes fonctions synchrones (`popular`, `latest`, `search`, `details`, `episodes`, `videos`, `recommendations`) et appelle un pont natif synchrone :

| Pont | Rôle |
| --- | --- |
| `http.get` / `http.post` (+ `getJSON`, `postJSON`) | Requêtes HTTP avec en-têtes, redirections et cookies partagés. |
| `html.parse` | Analyse DOM native (SwiftSoup) : `select`, `selectFirst`, `text`, `attr`, `html`… |
| `webview.solve` | Chargement dans une WKWebView invisible et attente de résolution des défis navigateur ; renvoie HTML, URL, cookies et User-Agent. |
| `crypto.*` | MD5, SHA-1, SHA-256, HMAC-SHA256, Base64. |
| `preferences.*` | Stockage clé/valeur persistant propre à l'extension. |
| `utils.*` | Journal, date, résolution d'URL, entités HTML, analyse HLS. |

Chaque extension JavaScript s'exécute dans son propre `JSContext`, sur une file d'arrière-plan dédiée. Les formats de dépôt, les schémas de données et chaque fonction des deux moteurs sont documentés dans [docs/EXTENSIONS.md](docs/EXTENSIONS.md).

---

## Dépendances

| Dépendance | Rôle | Licence |
| --- | --- | --- |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | Base SQLite locale (bibliothèque, épisodes, historique, préférences et dépôts d'extensions…). | MIT |
| [MPVKit](https://github.com/mpvkit/MPVKit) | Moteur MPV / FFmpeg / libass pour MKV, WebM et sous-titres ASS. Produit `MPVKit` (LGPL v3). | LGPL v3 |
| [Nuke](https://github.com/kean/Nuke) et NukeUI | Chargement et cache d'images, composant `LazyImage`. | MIT |
| [SwiftSoup](https://github.com/scinfu/SwiftSoup) | Analyse HTML native pour le pont `html.parse` et le shim `org.jsoup`. | MIT |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | Archives de sauvegarde `.zip` et extraction des archives APK. | MIT |

Le moteur Dalvik (`TachianimeKit/Sources/CDalvikVM`) est une bibliothèque C11 interne sans dépendance externe. Outils de build : XcodeGen, Xcode, GitHub Actions.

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

Le projet généré inclut automatiquement la cible C11 `CDalvikVM` (via `TachianimeKit/Package.swift`) et le bridging header `Tachianime/Tachianime-Bridging-Header.h` (via `project.yml`). L'auto-test du moteur Dalvik peut être lancé seul, sans Xcode :

```bash
python3 tools/dalvik_selftest/make_fixture.py /tmp/tachianime-dex-fixture.dex
cc -std=c11 -O2 -Wall -Wextra -I TachianimeKit/Sources/CDalvikVM/include \
  tools/dalvik_selftest/selftest.c \
  TachianimeKit/Sources/CDalvikVM/dex_parser.c \
  TachianimeKit/Sources/CDalvikVM/dalvik_vm.c \
  TachianimeKit/Sources/CDalvikVM/dalvik_interp.c \
  -lm -o /tmp/tachianime-dalvik-selftest
/tmp/tachianime-dalvik-selftest /tmp/tachianime-dex-fixture.dex
```

Le workflow GitHub Actions [`.github/workflows/build-ios.yml`](.github/workflows/build-ios.yml) exécute cet auto-test C11, puis compile l'application sur `macos-latest` à chaque `push` sur `main`, à chaque `pull_request` et sur demande (`workflow_dispatch`). Il publie l'artefact **`Tachianime-unsigned-ipa`** contenant **`Tachianime-unsigned.ipa`**, prêt à être installé avec SideStore ou AltStore. Les commandes détaillées, le téléchargement de l'artefact et les étapes d'installation sont dans [docs/BUILD.md](docs/BUILD.md).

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

Tachianime ne peut pas embarquer d'identifiants OAuth secrets. Pour chaque service, créez votre propre application développeur, puis renseignez ses identifiants dans **Plus → Trackers** (ou **Plus → Paramètres → Trackers** → Comptes et synchronisation) :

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

**Plus → Sauvegardes et stockage** (ou **Plus → Paramètres → Données → Sauvegardes**) permet de :

- exporter la bibliothèque, les catégories, les épisodes, l'historique, les extensions installées (scripts JavaScript et archives APK pour les sauvegardes `.zip`), les dépôts, les recherches sauvegardées, les liens de tracking et les réglages dans un fichier `.tachibackup.json` ou une archive `.tachibackup.zip` (contenant `backup.json`, `manifest.json`, `extensions/*.js` et `extensions/apk/*.apk`) ;
- partager ce fichier via la feuille iOS (Fichiers, iCloud Drive, AirDrop…) ;
- importer une sauvegarde depuis l'application Fichiers, avec remplacement des données et rechargement immédiat de tous les écrans ; une extension APK dont l'archive est absente ou illisible est ignorée et signalée dans le résumé d'import ;
- enregistrer et restaurer des sauvegardes dans iCloud Drive lorsque le conteneur iCloud est disponible (sinon, l'export via la feuille de partage vers iCloud Drive reste possible sans entitlement).

---

## Structure du dépôt

```
.
├── Tachianime/                  Coquille de l'app (TachianimeApp.swift, bridging header, Assets.xcassets)
├── TachianimeKit/               Swift Package : code Swift, cible C11 et ressources
│   ├── Package.swift
│   └── Sources/
│       ├── CDalvikVM/           Moteur Dalvik C11 (parseur DEX, VM, interpréteur, include/CDalvikVM.h)
│       └── TachianimeKit/       App, Core (dont Extensions/Dalvik et Shims), Features, Resources
├── docs/
│   ├── ARCHITECTURE.md          Modules, flux, base de données, moteur Dalvik, lecteur, services
│   ├── BUILD.md                 Compilation locale, auto-test C11, CI, installation
│   ├── CONTRACTS.md             Contrats internes de conception (référence historique)
│   └── EXTENSIONS.md            Guide des extensions Dalvik/APK et JavaScript
├── tools/
│   ├── dalvik_selftest/         Fixture DEX et auto-test C11 (ASan/UBSan compatibles)
│   └── validate_repo.py         Vérifications statiques du dépôt
├── project.yml                  Définition XcodeGen
├── .github/workflows/build-ios.yml
├── LICENSE
└── README.md
```

---

## Mentions légales

Tachianime est un outil de lecture et de gestion de bibliothèque. L'application ne fournit, n'héberge et ne distribue aucun contenu vidéo : les catalogues et flux proviennent exclusivement des extensions et des sites tiers que vous choisissez d'utiliser. Vous êtes responsable du respect des lois applicables, des droits d'auteur et des conditions d'utilisation des sources que vous consultez. Les extensions de démonstration ne référencent que des œuvres du domaine public ou des films libres.

Le projet est distribué sous licence MIT (voir [LICENSE](LICENSE)).
