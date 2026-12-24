# Tachianime

**Tachianime** est une application native iOS de streaming et de gestion d'animés, écrite en Swift et SwiftUI. Tout fonctionne sur l'iPhone ou l'iPad : il n'y a aucun compte à créer, aucun serveur intermédiaire et aucun ordinateur à laisser allumé. Les sources de contenu sont des extensions exécutées localement : des archives APK dont le bytecode Dalvik (`.dex`) est traduit en classes JVM puis exécuté sur l'appareil par le moteur bjvm (C11/Swift) couplé à des shims natifs iOS. Aucun moteur JavaScript n'est embarqué. Les données personnelles restent dans une base SQLite sur l'appareil.

- Cible : **iOS 17.0 et plus**, jusqu'à iOS 26 (effets Liquid Glass natifs avec repli sur les matériaux translucides classiques).
- Langages : Swift 6 (mode linguistique Swift 5) et SwiftUI pour l'application, C11 pour le traducteur DEX → JVM et le pont d'API, C (bjvm) pour la machine virtuelle JVM embarquée ; UIKit uniquement pour le lecteur vidéo et les ponts WebView.
- Projet : [github.com/Kix0u/Tachianime](https://github.com/Kix0u/Tachianime) — licence MIT.

---

## Fonctionnalités

### Bibliothèque

- Quatre dispositions : grille compacte, grille confortable, grille sans couverture et liste ; colonnes configurables de 2 à 6 en portrait et de 3 à 8 en paysage ; badges d'épisodes non vus, de téléchargements, de langue, de source, de suivi, de favori, d'épingle et bouton Continuer, activables individuellement.
- Catégories personnalisables : création, renommage, suppression, réorganisation, catégorie par défaut.
- Recherche instantanée, filtres tri-état (téléchargés, non vus, commencés, terminés, trackés, par service de suivi) et tris multiples (alphabétique, dernier épisode vu, date d'ajout, dernière mise à jour, épisodes non vus, total d'épisodes, score tracker, dernière sortie).
- **Fusion d'animés** : plusieurs fiches provenant de sources différentes sont regroupées en une seule entrée unifiée, avec la possibilité de les séparer à tout moment.
- **Migration en masse** : correspondance automatique des titres entre deux sources, conservation de la progression, des épisodes vus et des liens de tracking.
- **Thème dynamique** : une palette de couleurs est extraite de la pochette pour teinter la fiche de l'animé.

### Extensions, découverte et feed

- **Démarrage vierge** : aucun dépôt pré-enregistré ni extension de démonstration. Vous ajoutez librement vos propres URLs de dépôts `index.min.json` (format tableau ou objet), avec cache SQLite hors ligne, installation, mise à jour et désinstallation en un geste.
- **Moteur d'extensions APK/DEX (traduction DEX → JVM + bjvm)** : lecture ZIP de l'APK (ZIPFoundation) et extraction des `classes.dex` / `classesN.dex`, des traductions `assets/i18n/*.properties` et de l'icône ; analyse binaire du format DEX (en-tête 035–039, chaînes MUTF-8, types, prototypes, champs, méthodes, classes, `encoded_array`, `code_item`, contrôle strict des bornes) ; traduction une seule fois à l'installation en classes JVM standard (`.class`) regroupées dans un JAR mis en cache dans le dossier de l'extension ; exécution par la VM **bjvm** en C pur (interpréteur, sans JIT ni pages exécutables) avec les JAR officiels `kotlin-stdlib` et `kotlinx` ; stubs natifs générés pour les classes Android/JVM externes et routés vers les shims Swift ; résolution des méthodes, exceptions, champs et réflexion sur les classes de source.
- **Shims natifs iOS** : `okhttp3` (URLSession, en-têtes, redirections, intercepteurs, cookies partagés), `org.jsoup` (SwiftSoup + Kanna), `android.webkit.WebView` (WKWebView headless puis feuille interactive), `android.content.SharedPreferences` et `androidx.preference` (formulaires SwiftUI générés), cryptographie (CryptoSwift / CryptoKit : AES, RC4, HMAC, hachages), `okio.ByteString` / `okio.Buffer`, JSON (`org.json`, Gson, `kotlinx.serialization`), `lib-i18n`, `lib-dataimage`, `rx.Observable` / coroutines Kotlin, bibliothèques Kotlin / Java et classes de source.
- **Cloudflare et défis navigateur** : le shim WebView tente d'abord une résolution silencieuse en arrière-plan (WKWebView headless avec le même User-Agent que le client réseau), puis bascule automatiquement vers une feuille modale WKWebView interactive (barre d'adresse, rafraîchir, « Terminé ») si un CAPTCHA ou un défi persiste. Les cookies (`cf_clearance`) et le User-Agent sont synchronisés avec `HTTPCookieStorage` et le client réseau. Le bouton WebView reste accessible manuellement.
- **Préférences d'extension** : formulaire SwiftUI dynamique (sections, interrupteurs, listes, multi-sélection, texte, mot de passe) construit depuis l'écran de préférences natif de l'extension ; valeurs stockées dans un `UserDefaults` isolé par paquet (`app.tachianime.extension.<pkgName>`) avec miroir SQLite.
- **Explorer** : onglets Sources, Flux, Extensions et Migration ; sources épinglées et groupées par langue, filtre de langues, recherche globale en haut à droite ; gestion des dépôts, mises à jour disponibles avec « Tout mettre à jour », extensions installées (détails, préférences, sources activables, incognito, WebView, cookies, désinstallation) et catalogue par langue avec installation en un clic.
- **Catalogue par source** : populaires, derniers ajouts, recherche, modes grille compacte / grille confortable / liste, badge « En bibliothèque », ajout ou retrait rapide par appui long, pagination, filtres dynamiques (en-tête, séparateur, groupe repliable, liste, texte, case à cocher, tri-état, multi-sélection, tri), recherches sauvegardées.
- **Recherche globale** simultanée sur toutes les sources activées, résultats en carrousels par source, compteurs et filtre toutes sources / sources épinglées.
- **Feed** : recherches sauvegardées et dernières sorties agrégées sur plusieurs sources, filtres par source, pull-to-refresh.
- **Recommandations** : suggestions de la source et recommandations communautaires (AniList, MyAnimeList via Jikan).

### Fiche animé et lecteur vidéo

- Fiche complète : bannière en parallaxe, pochette, synopsis extensible, genres cliquables, statut, studio, année, favori, catégorie, suivi, édition des informations, recommandations.
- Liste des épisodes : tri, filtres (non vus, téléchargés, filler), sélection multiple, marquage vu / non vu en masse, téléchargement individuel ou par lot.
- **Lecteur natif** :
  - **KSPlayer 2.3.4 (FFmpegKit / libass / Metal / VideoToolbox)** pour l'ensemble des formats : MP4, HLS (`.m3u8`), MKV, WebM, sous-titres intégrés et externes `.ass` / `.ssa` / `.srt` / `.vtt`, pistes audio multiples, Picture-in-Picture, AirPlay et en-têtes HTTP personnalisés.
  - **AVPlayer** en moteur de repli si KSPlayer ne parvient pas à ouvrir un flux.
  - **Torrents natifs** (`magnet:` et `.torrent`) lus en streaming local séquentiel via le moteur SwiftyTorrent (paquet SPM `LibTorrentSPM`), sans serveur externe.
- Les en-têtes HTTP fournis par les extensions (Referer, User-Agent, Origin, Cookie) sont transmis fidèlement à chaque requête vidéo, piste audio et sous-titre externe.
- Barre supérieure Liquid Glass (retour, titre, épisode, verrouillage, PiP, AirPlay, pistes, réglages) et barre inférieure (timeline avec marqueurs Intro / Outro, temps écoulé / restant, transport, saut rapide +85 s configurable, qualité, vitesse, ratio d'aspect).
- Gestes tactiles : glissement vertical gauche (luminosité avec jauge), glissement vertical droit (volume avec jauge), glissement horizontal (seek avec timecode cible et delta), double-tap gauche / droite (± 10 s configurable), appui long (vitesse 2× avec badge).
- Vitesse de lecture de 0,25× à 3×, modes d'affichage (Ajuster, Remplir, Zoom, Étirer, 100 %), verrouillage des gestes avec déverrouillage discret, sélection de la source et de la qualité.
- Sous-titres personnalisables : délai ±ms, taille de police, couleur, contour / ombre et position verticale.
- **AniSkip** intégré : récupération automatique des intervalles d'intro, d'outro et de résumé via l'identifiant MyAnimeList / AniList, bouton « Passer l'intro / l'outro » et saut automatique optionnel.
- Reprise automatique de la position, marquage « Vu » au-delà d'un seuil configurable (85 % par défaut), lecture automatique de l'épisode suivant.
- Contrôles du centre de contrôle iOS, lecture en arrière-plan, maintien de l'écran allumé.

### Trackers, téléchargements, historique et sauvegardes

- **Trackers** : AniList, MyAnimeList, Kitsu, Simkl et Shikimori. Connexion OAuth2 native (`ASWebAuthenticationSession`), jetons stockés dans le trousseau iOS, synchronisation du nombre d'épisodes vus, du statut, du score et des dates.
- **Téléchargements hors-ligne** : file d'attente persistante en GRDB, ordonnée et réorganisable, concurrence configurable (1 à 5), téléchargement conditionné au Wi-Fi, pause / reprise, `URLSession` en arrière-plan avec en-têtes HTTP, HLS avec playlists, segments `.ts` / `.m4s`, clés AES-128 et pistes audio / sous-titres séparées réécrites dans un dossier local autonome, torrents et magnets via le moteur natif SwiftyTorrent, résolveur local pour une lecture hors-ligne immédiate, suppression automatique après visionnage.
- **File de téléchargement** : liste groupée par animé avec pochette, progression, vitesse instantanée, tri, réorganisation par glisser-déposer, actions par élément (déplacer en haut / en bas, annuler, annuler tout pour cet animé), bouton global Démarrer / Mettre en pause et « Tout annuler ».
- **Progression de lecture** : sauvegarde périodique en GRDB (épisodes et historique avec horodatage et durée cumulée), marquage automatique « Vu » au seuil configuré (85 % par défaut), synchro des trackers liés, mode Incognito et suppression du téléchargé.
- **Historique et statistiques** : historique chronologique avec reprise directe, temps de visionnage total, épisodes vus, animés complétés, répartition par genre, par score et activité mensuelle.
- **Sauvegardes** : export et import de la bibliothèque, des catégories, des épisodes, de l'historique, des extensions installées (paquets APK inclus), des dépôts, des recherches sauvegardées, des liens de tracking et des réglages au format `.tachibk` (Protobuf compressé en gzip, écrit avec SwiftProtobuf) ou `.json` lisible ; import des archives `.proto.gz` et `.zip` héritées ; partage via la feuille iOS, sauvegardes locales et iCloud Drive. Les jetons des trackers ne sont jamais exportés.

---

## Architecture

Le code applicatif vit dans un unique module Swift Package, `TachianimeKit`, accompagné d'une cible C11 interne `CDalvikVM`. La cible Xcode générée par XcodeGen héberge `TachianimeRootView`, le bridging header C ↔ Swift, la bibliothèque statique `BjvmEngine` (sources C de `Vendor/bjvm` : interpréteur JVM pur, sans JIT) et le dossier de ressources `Resources/JvmRuntime` (JAR `jdk23.jar`, Kotlin et Kotlinx officiels).

```
TachianimeKit/Sources/
├── CDalvikVM/            C11 : parseur DEX, traducteur DEX→.class, stubs natifs, pont d'API vers bjvm (CDalvikVM.h)
└── TachianimeKit/
    ├── App/             TachianimeRootView, RootTabView (5 onglets)
    ├── Core/
    │   ├── App/         AppEnvironment (composition root)
    │   ├── Models/      Anime, Episode, VideoSource, ExtensionModels, TrackerLink, BackupPayload…
    │   ├── Settings/    AppSettings (UserDefaults, clés typées, export)
    │   ├── Database/    AppDatabase (GRDB / SQLite), migrations, conformances
    │   ├── Stores/      LibraryStore (bibliothèque, historique, statistiques, fusion, migration)
    │   ├── Extensions/  ExtensionManager, façade JVM (bjvm), service de dépôts, WKWebView headless
    │   ├── DalvikVM/    Extracteur APK, wrapper VM, session, runtime, stockage, hôtes de source
    │   ├── ExtensionShims/ Shims natifs iOS (okhttp3, jsoup, androidx.preference, crypto, WebView…)
    │   ├── Player/      PlayerViewModel, VideoPlayerEngine (KSPlayer), TorrentStreamService, PlaybackProgressCoordinator, AniSkipService, AVPlayerEngine (repli)
    │   ├── Downloads/   DownloadManager (GRDB, URLSession arrière-plan, torrents), HLSDownloader (pistes audio/sous-titres)
    │   ├── Trackers/    TrackerManager, clients OAuth2 (AniList, MyAnimeList, Kitsu, Simkl, Shikimori), trousseau
    │   ├── Backup/      BackupService, BackupCreator, BackupRestorer, BackupCodec, modèles Protobuf (.tachibk)
    │   ├── Services/    Emplacements de compatibilité (réexport des services Trackers, Downloads et Backup)
    │   ├── DesignSystem/ Composants réutilisables, Liquid Glass avec repli iOS 17–25
    │   └── Utilities/   Correspondance de titres (migration), diagnostics
    └── Features/        Vues SwiftUI par domaine (Library, Details, AnimeDetail, MergeMigrate, PlayerUI, Downloads,
                         Browse, Search, Extensions, Feed, Updates, More, MoreSettings, History, Stats, Trackers,
                         Backup, Settings, Artwork)
```

Le détail des modules, des flux de données, des tables SQLite et du moteur d'extensions est décrit dans [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

### Moteur d'extensions en bref

Tachianime exécute directement les archives APK des dépôts `index.min.json` :

```
URL de dépôt → index.min.json (cache SQLite + repli hors ligne)
  → téléchargement APK → extraction ZIP des classes.dex / classesN.dex, i18n et icône
  → analyse DEX → traduction DEX→.class (cache JAR) → VM JVM bjvm (runtime Kotlin officiel) → stubs natifs → shims iOS
  → sources, filtres, préférences → épisodes et flux vidéo → lecteur (KSPlayer, repli AVPlayer) avec en-têtes HTTP
```

**Moteur JVM bjvm (APK/DEX)**

- L'archive APK est lue avec ZIPFoundation ; les fichiers `classes.dex` et `classesN.dex` (multi-dex) sont extraits. Les traductions `assets/i18n/*.properties` et l'icône de l'extension sont lus dans la même archive.
- À l'installation (validation), `DexToClass` traduit chaque DEX en classes JVM standard et écrit un JAR en cache dans le dossier de l'extension ; les ouvertures suivantes réutilisent ce JAR sans retraduire. Le backend C (`JvmBackend`) démarre la VM bjvm avec `jdk23.jar`, les JAR Kotlin/Kotlinx officiels et ce JAR, génère les stubs des classes externes (`NativeStubs`) et enregistre les méthodes natives vers les shims Swift.
- La VM découvre la fabrique de sources (`createSources`) ou la classe concrète dérivant de la classe de base des sources, indexe les méthodes et signatures DEX, puis exécute les hooks de catalogue : populaires, derniers ajouts, recherche, fiche, liste des épisodes, liste des vidéos, filtres et écran de préférences.
- Le calcul de l'identifiant de source (MD5 tronqué, bit de signe neutralisé) et les méthodes de haut niveau (`getPopularAnime`, `getLatestUpdates`, `getSearchAnime`, `getAnimeDetails`, `getEpisodeList`, `getVideoList`, `getUrlWithoutDomain`, `getVersionId`) sont exposés par l'hôte de source.
- Chaque extension possède sa propre session et sa propre file série : la VM n'est jamais partagée entre threads et les appels réseau ou WebView ne bloquent jamais le thread principal.
- Les réponses et objets sont convertis en modèles Swift (`ExtensionMetadata`, `FilterDefinition`, `ExtensionPreferenceField`, `AnimeDTO`, `EpisodeDTO`, `VideoSource`). Les filtres alimentent la feuille `SourceFilterSheet` et les préférences le formulaire `ExtensionPreferencesView`.

| Paquet / classe émulé | Implémentation native |
| --- | --- |
| `okhttp3.*` (`OkHttpClient`, `Request`, `Response`, `Headers`, `FormBody`, `MultipartBody`, `HttpUrl`, `Cookie`, intercepteurs) | `URLSession`, en-têtes, redirections et cookies partagés (`HTTPCookieStorage` + stockage WebView). |
| `org.jsoup.*` (`Jsoup`, `Document`, `Element`, `Elements`, `Attributes`) | SwiftSoup (+ Kanna pour XPath). |
| `android.webkit.WebView` / `WebViewClient` / `CookieManager` | WKWebView headless, bascule automatique vers une feuille WKWebView interactive en cas de défi, synchronisation des cookies et du User-Agent. |
| `android.content.SharedPreferences`, `androidx.preference.*` | `UserDefaults` isolé par paquet d'extension, miroir SQLite, formulaires SwiftUI générés (sections, listes, multi-sélection, texte, interrupteurs). |
| `javax.crypto.*`, `java.security.MessageDigest`, `javax.crypto.Mac`, `java.util.Base64`, `android.util.Base64` | CryptoSwift et CryptoKit (AES-CBC/ECB/CTR/GCM, RC4, HMAC, PBKDF2, MD5, SHA-1/256/384/512). |
| `org.json`, Gson, `kotlinx.serialization` (arbres JSON) | `JSONSerialization` / `Codable`. |
| `okio.ByteString`, `okio.Buffer`, `lib-i18n`, `lib-dataimage` | Objets Swift natifs, ressources `assets/i18n` extraites de l'APK, décodage des images `data:`. |
| `java.*`, `kotlin.*`, collections, `java.util.*`, `java.text.*`, `rx.Observable`, `kotlinx.coroutines` | Bibliothèques Swift natives (chaînes, nombres, dates, listes, ensembles, cartes, flux, coroutines synchrones). |
| Classes de source (`AnimeSource`, `AnimeHttpSource`, `ParsedAnimeHttpSource`, `ConfigurableAnimeSource`) | Hôte JVM : requêtes par défaut, filtres, préférences, extraction HTML et vidéos. |

Limites assumées du moteur d'extensions : les classes Android/JVM absentes des JAR runtime et des shims natifs sont remplacées par des stubs neutres ; les sources qui suspendent réellement une coroutine de haut niveau ou attendent un rappel asynchrone non pris en charge renvoient une erreur explicite ; le décodage générique typé `kotlinx.serialization` n'est pas pris en charge (les arbres JSON le sont). Les formats, filtres et préférences sont documentés dans [docs/EXTENSIONS.md](docs/EXTENSIONS.md).

---

## Dépendances

| Dépendance | Rôle | Licence |
| --- | --- | --- |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | Base SQLite locale (bibliothèque, épisodes, historique, préférences et dépôts d'extensions…). | MIT |
| [KSPlayer](https://github.com/kingslay/KSPlayer) | Moteur vidéo natif (FFmpegKit, libass, Metal, VideoToolbox) : MP4, HLS, MKV, WebM, sous-titres ASS/SSA/SRT/VTT, multi-audio, PiP et AirPlay. Version 2.3.4. | LGPL v3 (composants FFmpeg/Libass selon leurs licences) |
| [LibTorrentSMP](https://github.com/XITRIX/LibTorrentSMP) | Moteur torrent natif SwiftyTorrent / TorrentKit pour le streaming et le téléchargement `magnet:` et `.torrent` sur l'iPhone. Produit `LibTorrentSPM`. | BSD 3-Clause |
| [OpenSSL-Package](https://github.com/krzyzanowskim/OpenSSL-Package) | Framework dynamique `OpenSSL.framework` (OpenSSL 3.6.5) requis au lancement par `LibTorrent.framework`. Version 3.6.5000. | Apache 2.0 |
| [Nuke](https://github.com/kean/Nuke) et NukeUI | Chargement et cache d'images, composant `LazyImage`. | MIT |
| [SwiftSoup](https://github.com/scinfu/SwiftSoup) et [Kanna](https://github.com/tid-kijyun/Kanna) | Analyse HTML native pour le shim `org.jsoup` et l'extraction des extensions. | MIT |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | Archives de sauvegarde `.zip` et extraction des archives APK. | MIT |
| [Alamofire](https://github.com/Alamofire/Alamofire) | Client HTTP (dépôts, services). | MIT |
| [CryptoSwift](https://github.com/krzyzanowskim/CryptoSwift) | Primitives cryptographiques des shims (AES, HMAC, hachages). | MIT |
| [SwiftProtobuf](https://github.com/apple/swift-protobuf), [UIImageColors](https://github.com/jathu/UIImageColors), [KeychainAccess](https://github.com/kishikawakatsumi/KeychainAccess) | Protobuf, palette d'image, trousseau des trackers. | MIT |
| [bjvm](https://github.com/anematode/b-jvm) (`Vendor/bjvm`, commit `3fd56c74`) | Interpréteur JVM C pur (sans JIT) exécutant les classes traduites depuis les DEX. | MIT |

Le moteur d'extensions combine `TachianimeKit/Sources/CDalvikVM` (C11 interne : parseur DEX, traduction DEX→`.class`, stubs natifs, pont `dv_*`) et `Vendor/bjvm` (VM JVM C open-source, licence MIT, interpréteur pur sans JIT ni pages WX). Les JAR officiels `jdk23.jar`, `kotlin-stdlib`, `kotlin-stdlib-jdk8`, `kotlinx-serialization` et `kotlinx-coroutines` sont téléchargés par `scripts/fetch_jvm_runtime.sh` dans `Resources/JvmRuntime` puis copiés dans le bundle. Outils de build : XcodeGen, Xcode, GitHub Actions.

---

## Compilation

Prérequis : macOS avec Xcode 26 ou plus récent (le SDK iOS 26 est nécessaire pour compiler les blocs `#available(iOS 26.0, *)` et les effets Liquid Glass ; le déploiement reste iOS 17.0), XcodeGen, accès réseau pour les paquets Swift.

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

Le projet généré inclut la cible C11 `CDalvikVM` (via `TachianimeKit/Package.swift`), la bibliothèque statique `BjvmEngine` et les ressources `Resources/JvmRuntime` (via `project.yml`), ainsi que le bridging header `Tachianime/Tachianime-Bridging-Header.h`. Les JAR du runtime se téléchargent avec `bash scripts/fetch_jvm_runtime.sh` (réseau requis une fois, artefacts gitignorés). Les auto-tests du moteur peuvent être lancés seuls, sans Xcode :

```bash
bash scripts/fetch_jvm_runtime.sh
bash tools/bjvm_selftest/build_and_run.sh
bash tools/dex_to_class_selftest/run_selftest.sh
bash tools/jvm_backend_selftest/run_selftest.sh

python3 tools/dalvik_selftest/make_fixture.py /tmp/tachianime-dex-fixture.dex
cc -std=c11 -O2 -Wall -Wextra -Werror \
  -I TachianimeKit/Sources/CDalvikVM/include \
  -I TachianimeKit/Sources/CDalvikVM \
  tools/dalvik_selftest/parser_selftest.c \
  TachianimeKit/Sources/CDalvikVM/DexParser.c \
  -lm -o /tmp/tachianime-dex-parser-selftest
/tmp/tachianime-dex-parser-selftest /tmp/tachianime-dex-fixture.dex
```

Le workflow GitHub Actions [`.github/workflows/build-ios.yml`](.github/workflows/build-ios.yml) télécharge le runtime, exécute ces auto-tests (bjvm, traducteur DEX→classes, backend JVM, parseur DEX) et le test de fumée sur extensions réelles dans le job `verify` (`ubuntu-latest`), puis compile l'application et vérifie la présence des JAR runtime dans `Tachianime.app/JvmRuntime` dans le job `build` (`macos-26-intel`), à chaque `push` sur `main`, à chaque `pull_request` et sur demande (`workflow_dispatch`). Il publie l'artefact **`Tachianime-unsigned-ipa`** contenant **`Tachianime-unsigned.ipa`**, prêt à être installé avec SideStore ou AltStore. Les commandes détaillées, le téléchargement de l'artefact et les étapes d'installation sont dans [docs/BUILD.md](docs/BUILD.md).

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
| AniList | `tachianime://oauth/anilist` | Flux implicite : seul le Client ID est nécessaire (AniList → Settings → Developer). |
| MyAnimeList | `tachianime://oauth/myanimelist` | Flux code d'autorisation + PKCE (`plain`) ; Client ID (Client Secret facultatif pour les clients publics PKCE). |
| Kitsu | `tachianime://oauth/kitsu` | Flux code d'autorisation ; Client ID et Client Secret. Certaines applications Kitsu ne permettent pas ce flux pour les clients publics : l'erreur renvoyée par l'API est alors affichée. |
| Simkl | `tachianime://oauth/simkl` | Flux code d'autorisation + PKCE (`S256`) ; Client ID. |
| Shikimori | `tachianime://oauth/shikimori` | Flux code d'autorisation + PKCE (`S256`) ; Client ID et Client Secret. |

Une fois connecté, liez un animé à un tracker depuis sa fiche (**Suivi**), puis activez ou non la synchronisation automatique. Les jetons d'accès et de rafraîchissement, ainsi que les secrets client, sont conservés dans le trousseau iOS (`app.tachianime.trackers`) et ne figurent jamais dans les sauvegardes.

---

## Sauvegardes

**Plus → Sauvegardes et stockage** (ou **Plus → Paramètres → Données → Sauvegardes**) permet de :

- exporter la bibliothèque, les catégories, les épisodes, l'historique, les extensions installées (paquets APK inclus dans les archives `.tachibk`), les dépôts, les recherches sauvegardées, les liens de tracking et les réglages dans une archive `.tachibk` (Protobuf compressé en gzip) ou un fichier `.json` lisible ;
- partager ce fichier via la feuille iOS (Fichiers, iCloud Drive, AirDrop…) ;
- importer une sauvegarde depuis l'application Fichiers (`.tachibk`, `.proto.gz`, `.json` ou archive `.zip` héritée), avec remplacement des données et rechargement immédiat de tous les écrans ; une extension APK dont l'archive est absente ou illisible est ignorée et signalée dans le résumé d'import ;
- enregistrer, restaurer et supprimer des sauvegardes locales ou dans iCloud Drive lorsque le conteneur iCloud est disponible, avec sauvegarde automatique planifiable (intervalle de 1 à 30 jours) ; l'export via la feuille de partage vers iCloud Drive reste possible sans entitlement.

---

## Structure du dépôt

```
.
├── Tachianime/                  Coquille de l'app (TachianimeApp.swift, bridging header, Assets.xcassets)
├── TachianimeKit/               Swift Package : code Swift et cible C11
│   ├── Package.swift
│   └── Sources/
│       ├── CDalvikVM/           C11 : DexParser, DexToClass, NativeStubs, JvmBackend, include/CDalvikVM.h
│       └── TachianimeKit/       App, Core (DalvikVM, ExtensionShims, Extensions…), Features
├── Vendor/bjvm/                 VM JVM C open-source (interpréteur pur, sans JIT) + pont tjvm_bridge
├── Resources/JvmRuntime/        JAR runtime officiels (jdk23.jar, Kotlin, Kotlinx), téléchargés au build
├── scripts/fetch_jvm_runtime.sh Téléchargement vérifié (SHA-256) des JAR runtime
├── docs/
│   ├── ARCHITECTURE.md          Modules, flux, base de données, moteur d'extensions, lecteur, services
│   ├── BUILD.md                 Compilation locale, auto-tests C11, CI, installation
│   ├── CONTRACTS.md             Contrats internes de conception (référence historique)
│   └── EXTENSIONS.md            Guide des extensions APK/DEX, dépôts, filtres et préférences
├── tools/
│   ├── bjvm_selftest/           Compilation bjvm + exécution de classes Java/Kotlin réelles
│   ├── dex_to_class_selftest/   Traduction DEX→classes/JAR et exécution sur bjvm
│   ├── jvm_backend_selftest/    Auto-test complet du backend dv_* sur bjvm + shims natifs
│   ├── dalvik_selftest/         Fixture DEX et auto-tests C11 (parseur, backend)
│   └── validate_repo.py         Vérifications statiques du dépôt
├── project.yml                  Définition XcodeGen
├── .github/workflows/build-ios.yml
├── LICENSE
└── README.md
```

---

## Mentions légales

Tachianime est un outil de lecture et de gestion de bibliothèque. L'application ne fournit, n'héberge et ne distribue aucun contenu vidéo : les catalogues et flux proviennent exclusivement des extensions et des sites tiers que vous choisissez d'utiliser. Vous êtes responsable du respect des lois applicables, des droits d'auteur et des conditions d'utilisation des sources que vous consultez.

Le projet est distribué sous licence MIT (voir [LICENSE](LICENSE)).
