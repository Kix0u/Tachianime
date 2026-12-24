# Architecture de Tachianime

Ce document décrit l'organisation interne de l'application : couches, base de données, moteur d'extensions, lecteur vidéo, services et flux de données.

## 1. Principes

- **100 % local** : aucune API interne, aucun serveur, aucun compte Tachianime. L'application parle uniquement aux sources choisies par l'utilisateur (extensions) et à quelques API publiques optionnelles (AniSkip, AniList, Jikan, services de tracking).
- **Un seul module de code** : tout le code applicatif est compilé dans le module Swift Package `TachianimeKit`. La cible Xcode `Tachianime` ne contient que `TachianimeApp.swift` et le catalogue d'assets (icône, couleur d'accentuation, fond de lancement).
- **État observable sur le thread principal** : les stores et services exposés à SwiftUI sont des `ObservableObject` annotés `@MainActor`. Les calculs lourds (réseau, bytecode Dalvik, décodage, fichiers) s'exécutent hors du thread principal.
- **iOS 17 minimum, iOS 26 prêt** : les API récentes (Liquid Glass, `tabBarMinimizeBehavior`) sont isolées derrière `if #available(iOS 26.0, *)`. Les vues utilisent sinon des matériaux translucides classiques.
- **Pas de backend, pas de magie** : chaque écran est alimenté par un service du contrat `docs/CONTRACTS.md` (document interne de conception). Les modèles partagés vivent dans `Core/Models`.
- **Indépendance** : Tachianime est un projet autonome ; aucune dédicace, mention ou crédit à une autre application n'apparaît dans l'interface, le code, la documentation ou le README.

## 2. Schéma général

```
                         ┌──────────────────────────────────────────┐
                         │        TachianimeApp (@main)             │
                         │   WindowGroup { TachianimeRootView() }   │
                         └────────────────────┬─────────────────────┘
                                              │
                    ┌─────────────────────────▼──────────────────────────┐
                    │  TachianimeRootView  (AppEnvironment, thème, tint) │
                    │  RootTabView : Bibliothèque · Mises à jour ·      │
                    │                Historique · Explorer · Plus        │
                    └───┬───────────┬───────────┬───────────┬────────────┘
                        │           │           │           │
          ┌─────────────▼─┐ ┌───────▼──────┐ ┌──▼────────┐ ┌▼──────────────┐
          │  LibraryStore │ │ExtensionMgr. │ │TrackerMgr.│ │DownloadManager│
          │  (GRDB + UI)  │ │(Dalvik+shims)│ │(OAuth2)   │ │(URLSession+HLS)│
          └───────┬───────┘ └───────┬──────┘ └─────┬─────┘ └───────┬───────┘
                  │                 │              │               │
          ┌───────▼─────────────────▼──────────────▼───────────────▼───────┐
          │                     AppDatabase (GRDB / SQLite WAL)            │
          └───────────────────────────────┬───────────────────────────────┘
                                          │
          ┌───────────────────────────────▼───────────────────────────────┐
          │  Disque : Application Support/Tachianime/ (SQLite, Downloads, APK) │
          │  Trousseau iOS : jetons et secrets des trackers               │
          │  Bundle de l'app : icônes, assets et couleurs                 │
          └───────────────────────────────────────────────────────────────┘
```

Services transverses :

- `AppSettings` (`Core/Settings`) : préférences `UserDefaults` typées (`appearance.*`, `library.*`, `player.*`, `downloads.*`, `trackers.*`, `content.*`, `feed.*`), observées par SwiftUI via `@Published var revision`.
- `BackupService` : sérialise la base et les réglages, exporte en JSON ou ZIP, restaure et gère iCloud Drive.
- `PlayerViewModel` / `PlayerScreen` : créés à la demande pour chaque lecture, ils consomment `AppEnvironment` (extensions, bibliothèque, téléchargements, trackers, réglages).

## 3. Composition et cycle de vie

`Core/App/AppEnvironment.swift` est la racine de composition (`@MainActor`, `ObservableObject`). Son initialiseur construit, dans l'ordre :

1. `AppDatabase.makeDefault()` — base fichier `Application Support/Tachianime/tachianime.sqlite`, repli en mémoire si l'ouverture échoue.
2. `AppSettings.shared`.
3. `ExtensionManager(database:settings:)`.
4. `TrackerManager(database:settings:)`.
5. `LibraryStore(database:settings:trackers:extensions:)`.
6. `DownloadManager(database:settings:)`.
7. `BackupService(database:settings:extensions:trackers:library:downloads:)`.

`TachianimeRootView` crée `AppEnvironment` (`@StateObject`), l'injecte dans l'environnement SwiftUI, applique le thème (`preferredColorScheme`) et la teinte d'accentuation (`Color(hex: settings.accentHex)`), puis lance `await env.bootstrap()` dans `.task`. Le bootstrap charge les trackers, la bibliothèque et les téléchargements, purge d'éventuels anciens dépôts embarqués, recharge les dépôts ajoutés par l'utilisateur (démarrage vierge : aucun dépôt ni extension pré-enregistré), puis recharge les vues. `TachianimeRootView` attache aussi `.presentsExtensionWebView()` pour présenter la feuille WebView interactive partagée.

Les stores publient leurs changements via `@Published` et, pour les modifications issues d'un autre service, via `NotificationCenter` :

| Notification | Émetteur | Consommateurs |
| --- | --- | --- |
| `.tachianimeLibraryDidChange` | `LibraryStore`, `DownloadManager`, restauration | Bibliothèque, fiches, widgets internes |
| `.tachianimeDownloadsDidChange` | `DownloadManager`, `BackupService` | `DownloadsView` |
| `.tachianimeExtensionsDidChange` | `ExtensionManager` | `BrowseScreen`, `ExtensionsTabView`, `ExtensionDetailsScreen` |
| `.tachianimeTrackersDidChange` | `TrackerManager` | fiches, feuille de suivi |
| `.tachianimeHistoryDidChange` | `LibraryStore` | historique, statistiques |

## 4. Couche de données

### 4.1 SQLite avec GRDB

`Core/Database/AppDatabase.swift` encapsule un `DatabaseQueue` GRDB 7, avec clés étrangères activées et journalisation WAL. Les migrations sont définies dans `Migrations.swift` (`DatabaseMigrator`, migrations `v1_initial` et `v2_dalvik_extensions`). La migration `v2_dalvik_extensions` est additive : elle ajoute les colonnes `kind`, `packageName`, `apkPath`, `versionCode` et `sources` à `extension`, crée la table `repositoryIndex` (cache des index de dépôts) et l'index `extension_kind`, sans modifier les données existantes (les enregistrements historiques restent lisibles, les nouvelles extensions étant de type `dalvikAPK`). Les modèles Codable de `Core/Models` servent de records via `RecordConformances.swift`.

| Table | Clé | Contenu |
| --- | --- | --- |
| `anime` | `id` (`sourceId\|url`) | Métadonnées de l'animé, état de bibliothèque (`inLibrary`, `favorite`, `pinned`, `categoryId`, `mergedInto`, `dateAdded`, `lastUpdated`), identifiants MAL/AniList, couverture personnalisée. |
| `episode` | `id` (`animeId\|url`) | Numéro, titre, groupe, date, filler, `seen`, `lastSeenAt`, `lastPosition`, `duration`, `downloaded`, favori, ordre. |
| `category` | `id` auto | Nom, ordre de tri, catégorie par défaut (« Par défaut » créée par la migration). |
| `history` | `id` auto | Anime, épisode, titres, numéro, source, vignette, date, position, durée. |
| `extension` | `id` | Métadonnées d'extension installée : genre (`dalvikAPK`), paquet, chemin relatif de l'APK, version et code de version, langue, NSFW, sources déclarées, dépôt d'origine, activation. |
| `extensionPreference` | (`extensionId`, `key`) | Miroir SQLite des préférences JSON propres à chaque extension ; la source de vérité est le `UserDefaults` isolé par paquet (`app.tachianime.extension.<pkgName>`). |
| `repository` | `url` | Dépôts ajoutés par l'utilisateur (URL, nom, dernière actualisation). |
| `repositoryIndex` | `url` | Cache local du dernier index de dépôt téléchargé (`index.min.json` : charge utile JSON et date de récupération), utilisé pour l'installation et le repli hors ligne. |
| `savedSearch` | `id` auto | Recherches sauvegardées pour le feed (source, requête, filtres JSON). |
| `trackerLink` | `id` (`animeId\|tracker`) | Lien vers une entrée distante : identifiant, statut, score, progression, dates, dernière synchro. |
| `download` | `id` (= `episodeId`) | URL distante, chemin local, qualité, en-têtes, sous-titres, statut, progression, octets, indicateur « vu ». |

`AppDatabase` expose un CRUD explicite pour chaque entité, `upsertAnimeMetadata` (rafraîchit les métadonnées sans écraser l'état de bibliothèque), `snapshotForBackup()` et `restore(payload:replaceExisting:)` (transaction unique, ordre respectant les dépendances, compteurs renvoyés dans `BackupImportSummary`).

### 4.2 `LibraryStore`

`Core/Stores/LibraryStore.swift` est le cerveau de la bibliothèque :

- `reload()` reconstruit les `LibraryEntry` (nombre d'épisodes non vus et téléchargés, dernier épisode, épisodes totaux, état de tracking, progression tracker) à partir de la base, ainsi que les catégories, l'historique (500 dernières entrées) et les statistiques.
- `displayedEntries` applique la catégorie sélectionnée, le filtre (`LibraryFilter`), le tri (`LibrarySort`) et place les épinglés en tête.
- `episodes(for:includeMerged:)` agrège les épisodes de la fiche principale et de ses fiches fusionnées.
- `saveEpisodes(_:for:)` convertit les `EpisodeDTO` d'une extension en `Episode`, conserve l'état local (vu, position, durée, téléchargé, favori), met à jour `sortOrder` et supprime les épisodes obsolètes (sauf ceux déjà téléchargés).
- `setEpisodeSeen` / `markAllEpisodesSeen` mettent à jour la progression et déclenchent, si la synchronisation automatique est active, `TrackerManager.syncEpisodeSeen(anime:episodeNumber:)`. Pour un épisode appartenant à une fiche fusionnée, le tracker de la fiche principale est utilisé.
- **Fusion** : `mergeAnime(primaryId:secondaryIds:)` marque chaque fiche secondaire `mergedInto = primary.id` et `inLibrary = false` ; ses épisodes restent en base et remontent dans la fiche principale. `unmergeAnime` rétablit la fiche.
- **Migration en masse** : `migrationCandidates(from:to:)` recherche chaque animé de la bibliothèque dans la source cible via `ExtensionManager.search`, compare les titres avec `TitleMatcher` (normalisation accents/casse/ponctuation, Jaccard, inclusion de tokens, distance de Levenshtein) et retient une correspondance à partir de 55 %. `migrate(_:)` crée la fiche cible, récupère ses épisodes, recopie l'état vu et les positions par numéro d'épisode, déplace les liens de tracking et retire l'ancienne fiche de la bibliothèque.
- **Statistiques** (`recomputeStatistics`) : temps total visionné, épisodes vus, animés complétés, animés en bibliothèque, épisodes téléchargés, répartition par genre, par score (liens de tracking normalisés sur 10) et activité des six derniers mois.

## 5. Moteur d'extensions

### 5.1 Composants

| Fichier | Rôle |
| --- | --- |
| `Core/Extensions/ExtensionManager.swift` | Façade `@MainActor` : dépôts, installation, mises à jour, cycle de vie, cache des définitions et filtres, catalogue, recherche globale, feed, recherches sauvegardées, préférences, cookies, recommandations. |
| `Core/Extensions/ExtensionRuntime.swift` | Façade d'exécution JVM (bjvm) : métadonnées, validation d'APK (`validate(apkData:expectedId:)`), champs de préférences, invalidation et élagage du cache. |
| `Core/Extensions/JvmExtensionRuntime.swift` | Sessions JVM bjvm paresseuses par extension (file série dédiée), validation d'APK, métadonnées et filtres. Seul runtime d'extensions utilisé. |
| `Core/DalvikVM/DalvikSession.swift` | Cycle d'une session JVM bjvm : chargement de l'APK, extraction de tous les `classes*.dex` et de l'i18n, fusion et vérification du JAR traduit, découverte des sources, SDK de source (`getPopularAnime`, `getLatestUpdates`, `getSearchAnime`, `getAnimeDetails`, `getEpisodeList`, `getVideoList`, `getUrlWithoutDomain`, `getVersionId`), collecte des filtres et de l'écran de préférences. |
| `Core/DalvikVM/ApkExtractor.swift` | Lecture ZIP de l'APK (ZIPFoundation) : `classes.dex` / `classesN.dex`, traductions `assets/i18n/*.properties`, icône, nom de paquet, version. |
| `Core/DalvikVM/DalvikExtensionStorage.swift` | Stockage des APK sous `Application Support/Tachianime/Extensions/<id>/<version>.apk`, chemins relatifs et suppression. |
| `Core/DalvikVM/ExtensionSourceShims.swift` | Shims des classes de source : modèles, filtres, requêtes HTTP par défaut, extraction HTML, écran de préférences. |
| `Core/DalvikVM/DalvikTypes.swift`, `DalvikVM.swift` | Wrapper Swift de la VM (`DVValue`, shims natifs, conversions), `DalvikPreferenceStore` (UserDefaults par paquet + miroir SQLite + amorce). |
| `Core/ExtensionShims/*.swift` | Shims natifs iOS (23 fichiers) : `Lang*` (Java/Kotlin/collections/Jsoup), `KotlinStdlibShims` (types fonction `Function0`…`Function22`/`FunctionN`, lambdas, `Result`, coroutines de base, `ArrayDeque`, `ComparisonsKt`…), `Platform*` (okhttp3, okio, crypto, coroutines, data-image, support i18n/Ressources, Android, préférences, sérialisation, WebView/WebSupport, ponts complémentaires `PlatformExtraShims`/`PlatformInjektShims`/`PlatformNetworkShims`), `WebViewBridgeController`, `ExtensionPreferencesBridge`. |
| `TachianimeKit/Sources/CDalvikVM/` | Bibliothèque C11 : `include/CDalvikVM.h` (API publique), `DexParser.h` / `DexParser.c` (format DEX, `code_item`, `encoded_array`, bornes strictes), `DexToClass.h` / `DexToClass.c` (traduction DEX → `.class` et écriture JAR), `NativeStubs.h` / `NativeStubs.c` (stubs des classes externes et routage natif), `JvmBackend.h` / `JvmBackend.c` (API `dv_*` implémentée au-dessus de bjvm, résolution de méthodes, heap et champs). |
| `Vendor/bjvm/` | VM JVM C open-source (licence MIT, commit `3fd56c74` documenté dans `UPSTREAM.md`) : interpréteur pur sans JIT ni pages WX, natifs JDK, pont `bridge/tjvm_bridge.{h,c}`. Compilée dans la cible statique `BjvmEngine` (`project.yml`). |
| `Resources/JvmRuntime/` | JAR runtime officiels (`jdk23.jar`, `kotlin-stdlib`, `kotlin-stdlib-jdk8`, `kotlinx-serialization-core/json`, `kotlinx-coroutines-core`), téléchargés par `scripts/fetch_jvm_runtime.sh`, embarqués dans le bundle et copiés dans le dossier de ressources `JvmRuntime`. |
| `Core/Extensions/HeadlessWebView.swift` | `WKWebView` invisible sur le `@MainActor` : résolution silencieuse des défis (Cloudflare, interstitiels), détection de CAPTCHA, bascule automatique vers la feuille interactive, extraction HTML / URL / cookies / User-Agent. |
| `Core/ExtensionShims/WebViewBridgeController.swift` | `WebViewBridgeController.shared`, `ExtensionWebViewSheet` (barre d'adresse, rafraîchir, « Terminé », progression, bandeau de défi) et modificateur `.presentsExtensionWebView()`. |
| `Core/Extensions/ExtensionRepositoryService.swift` | Résolution des URL d'index et d'APK (absolue ou relative à l'index), téléchargement, vérification SHA-256, lecture des icônes. |
| `Core/Extensions/RecommendationsService.swift` | Recommandations communautaires : AniList GraphQL (`Media.recommendations`) et Jikan v4 (`/anime/{malId}/recommendations`). |
| `Features/Browse/*.swift` | Explorer : `BrowseScreen` (Sources, Flux, Extensions, Migration), `SourcesTabView`, `ExtensionsTabView`, `ExtensionReposView`, `ExtensionDetailsScreen`, `MigrationSourcesTabView`, `BrowseSourceScreen`, `SourceFilterSheet`, `GlobalSearchScreen`, `FeedScreen`, `BrowsePreferences`, composants partagés. |

### 5.2 Exécution

- Une extension APK est identifiée par son paquet ; chaque session charge l'archive `.apk`, en extrait les fichiers `classes.dex` et `classesN.dex`, puis crée la `DalvikVM` C11 et enregistre les shims natifs (`installPlatformShims`, `installLanguageShims`, `installSourceShims`) avant de charger les DEX.
- La VM découvre une fabrique de sources (`createSources`) ou, à défaut, une classe concrète dérivant de la classe de base des sources. Les classes, méthodes et signatures sont indexées depuis les tables DEX pour le dispatch et l'instanciation.
- Résolution des méthodes : côté C (`resolve_method`), la recherche parcourt la classe et ses superclasses, suit les méthodes pont (covariance), les interfaces et les classes émulées, puis les handlers natifs en dernier recours. `dv_vm_resolve_signature` transmet la signature retenue au pont Swift : `DVLInvoke.callMethod` effectue un appel unique et remonte l'erreur réelle. Les appels `invoke` des lambdas et références de méthode sont routés vers `kotlin.jvm.functions.FunctionN` et les objets fonction du DEX ; `check-cast`/`instance-of` utilisent en plus une table d'assignabilité des types natifs (OkHttp `Response` → `Closeable`, Okio, Jsoup, collections, Android, JSON).
- Chaque appel (populaires, derniers, recherche, fiche, épisodes, vidéos) s'exécute de façon synchrone sur la file série de l'extension : la VM n'est jamais partagée entre threads. Les opérations réseau et WebView bloquent cette file uniquement, jamais le thread principal.
- Le bytecode n'a pas de ramasse-miettes : les objets restent vivants jusqu'à la destruction de la session. Les exceptions Dalvik sont converties en `ExtensionError.dalvik` avec un message lisible.
- Les shims réseau (`okhttp3`) s'appuient sur `URLSession` via `DalvikPlatformSupport` : en-têtes, redirections, délais, intercepteurs Java ou natifs, `FormBody`, `MultipartBody`, `HttpUrl`, `Cookie`/`CookieJar`. Avant chaque requête, les cookies sont fusionnés depuis `HTTPCookieStorage.shared` et `PlatformCookieStore` ; les `Set-Cookie` reçus sont recopiés dans les deux stockages. Le User-Agent par défaut est `DalvikPlatformSupport.defaultUserAgent`. Les réponses `data:image/...` sont décodées localement (`PlatformDataImageShims`).
- Les shims HTML (`org.jsoup`) reposent sur SwiftSoup (et Kanna pour XPath) ; les shims `lib-i18n` lisent les traductions extraites de l'APK via `DalvikShimHost.i18n` et les ressources `.properties` ; la cryptographie (AES, RC4, HMAC, PBKDF2, hachages) s'appuie sur CryptoSwift et CryptoKit ; `okio.ByteString`/`okio.Buffer` et `ResponseBody.byteStream()`/`source()`/`charStream()` sont disponibles.
- `getFilterList()` construit les définitions de filtres (en-tête, séparateur, groupe repliable, texte, case à cocher, tri-état, liste, multi-sélection, tri) rendues par `SourceFilterSheet` (et son alias `S6FilterSheet`). Les valeurs sont transmises au moteur sous les clés `f0`, `f1`… dans l'ordre de la liste.
- `setupPreferenceScreen(...)` alimente `ExtensionPreferenceField` (section, titre, résumé, type, valeur par défaut, options) et le formulaire SwiftUI `ExtensionPreferencesView` (interrupteurs, listes, multi-sélection, texte, mot de passe). Les valeurs sont persistées dans `DalvikPreferenceStore` (`UserDefaults` isolé par paquet, miroir `extensionPreference`) et relues par les shims `SharedPreferences`/`androidx.preference`.
- Limites explicites : les sources qui suspendent réellement une coroutine haut niveau (`COROUTINE_SUSPENDED`) renvoient une erreur claire ; le décodage générique typé de `kotlinx.serialization` n'est pas pris en charge (les arbres JSON le sont) ; le manifeste binaire Android n'est pas analysé.

### 5.3 WebView, défis Cloudflare et cookies

- `PlatformWebSupport.solve(urlString:userAgent:timeout:)` et `HeadlessWebViewSolver` exécutent d'abord une résolution **silencieuse** dans un `WKWebView` headless sur le `@MainActor`, avec le même User-Agent que le client réseau (celui de la requête d'origine ou `DalvikPlatformSupport.defaultUserAgent`).
- Les défis anti-bot sont détectés par URL, titre et contenu (Cloudflare « Just a moment », `cf-chl`, challenge-platform, hCaptcha, reCAPTCHA, Turnstile, « Verify you are human », Ray ID). Si le défi se résout pendant la fenêtre d'attente silencieuse (8 s de grâce), le HTML, l'URL finale, les cookies et l'User-Agent sont renvoyés normalement.
- Si le défi persiste ou si le délai expire avec un challenge actif, `HeadlessWebViewSolver` bascule **automatiquement** vers la feuille modale interactive via `WebViewBridgeController.shared.presentAndWait(...)`. L'utilisateur valide le CAPTCHA puis touche « Terminé » ; la feuille renvoie le HTML, l'URL, les cookies et l'User-Agent finaux.
- `ExtensionWebViewSheet` (attachée à la racine par `.presentsExtensionWebView()`) offre une barre d'adresse éditable avec bouton « Aller », un bouton rafraîchir, un bouton « Terminé », un indicateur de progression et un bandeau de défi/erreur. `WebViewBridgeController.shared.present(url:userAgent:headers:)` permet d'ouvrir la même feuille manuellement (bouton WebView des écrans Source et Détails d'extension).
- Après chaque résolution (silencieuse ou interactive), les cookies (`cf_clearance` inclus) sont synchronisés dans `HTTPCookieStorage.shared` et dans `PlatformCookieStore.shared`, avec le User-Agent associé ; `CookieManager.getCookie(url)` fusionne les deux sources et le shim `okhttp3` les envoie aux requêtes suivantes. `ExtensionManager.clearCookies()` vide ces stockages.
- Les appels Dalvik vers `WebView.loadUrl`, `loadDataWithBaseURL`, `evaluateJavascript` ou `CookieManager` basculent sur le `@MainActor` via un sémaphore côté session : la file série de l'extension attend le résultat sans jamais bloquer le thread principal.

### 5.4 Dépôts, installation et catalogue

- **Démarrage vierge** : `bootstrap()` ne crée aucun dépôt par défaut ; il purge d'éventuels anciens dépôts embarqués ou liens `bundled://` et recharge les dépôts ajoutés par l'utilisateur.
- Un dépôt est un fichier `index.min.json` accessible en HTTP(S). Tachianime accepte le format tableau des dépôts APK (`pkg`, `apk`, `version`, `code`, `lang`, `nsfw`, `name`, `sources[]`) et le format objet (`extensions[]` avec `pkg` et `apk`, ou `id`/`name`/`version`/`lang`/`nsfw`/`icon`/`summary`/`apk`/`sources`). Le contenu de l'index est mis en cache dans `repositoryIndex` et sert de repli hors ligne si le téléchargement échoue.
- Les URL d'APK relatives sont résolues par rapport à l'URL de l'index (`ExtensionRepositoryService.resolveAPKURL`). L'installation télécharge l'archive (taille contrôlée), vérifie le SHA-256 lorsqu'il est fourni, extrait et valide tous les `classes*.dex` avec une session JVM temporaire (`ExtensionRuntime.validate(apkData:expectedId:)`), découvre les sources et leurs métadonnées, écrit l'APK sous `Application Support/Tachianime/Extensions/<id>/<version>.apk`, puis enregistre le record SQLite. En cas d'échec, aucun fichier ni record n'est conservé.
- La mise à jour (`updateExtension`, `updateAllExtensions`) remplace l'APK, invalide la session et conserve les préférences ; la désinstallation supprime le record, ses préférences et le dossier de l'extension.
- `SourcesTabView` construit les sources depuis les extensions actives (`sources` déclarées ou source implicite), applique les épingles, les langues activées (`BrowsePreferences`) et le masquage NSFW, puis ouvre `BrowseSourceScreen` en mode populaires ou derniers.
- `BrowseSourceScreen` gère les modes Populaires / Derniers / Recherche, les trois modes d'affichage persistés (`tachianime.browse.sourceLayout`), la pagination, le badge « En bibliothèque », l'ajout/retrait rapide par appui long, la feuille de filtres, les recherches sauvegardées, le bouton WebView et l'accès aux préférences de l'extension.
- `GlobalSearchScreen` interroge toutes les sources actives en parallèle (`ExtensionManager.globalSearch`), groupe les résultats par source avec compteurs et propose les filtres « Toutes les sources », « Épinglées » et « Avec résultats uniquement ».
- `feedSections` construit une section par recherche sauvegardée plus une section « Dernières sorties » par extension active avec `supportsLatest`, avec déduplication ; `FeedScreen` agrège ces sections, permet de filtrer par source, de gérer les recherches enregistrées et de rafraîchir l'ensemble.
- `allRecommendations` combine les suggestions de la source (`recommendations(anime)` de l'extension) et les recommandations AniList / Jikan. Les extensions marquées NSFW sont masquées dans la recherche globale et le feed lorsque le réglage « Masquer le contenu NSFW » est actif.

## 6. Lecteur vidéo

### 6.1 Double moteur

`Core/Player/PlayerEngine.swift` définit le protocole `PlayerEngine` (`@MainActor`) : chargement, lecture / pause, seek, vitesse, mode d'image, pistes audio et sous-titres, Picture-in-Picture, rappels de temps, d'état et d'erreur.

| Moteur | Fichiers | Technologies | Cas d'usage |
| --- | --- | --- | --- |
| KSPlayer | `VideoPlayerEngine.swift` | KSPlayer 2.3.4 (FFmpegKit 6.1.x : FFmpeg, libass), Metal / VideoToolbox | Moteur principal : MP4, HLS, MKV, WebM, multi-audio, sous-titres `.ass` / `.ssa` / `.srt` / `.vtt`, PiP et AirPlay. |
| AVPlayer | `AVPlayerEngine.swift` | `AVPlayer`, `AVPlayerLayer`, `AVPictureInPictureController`, `AVRoutePickerView`, `AVMediaSelectionGroup` | Moteur de repli si KSPlayer échoue ; HLS `.m3u8`, MP4, MOV, M4V, TS ; PiP natif, AirPlay, sous-titres VTT et SRT convertis en WebVTT. |

Règles de sélection (dans `PlayerViewModel`) :

- les flux `magnet:` et `.torrent` passent d'abord par `TorrentStreamService` (LibTorrentSPM) qui expose un flux HTTP local séquentiel, puis par le lecteur ;
- toutes les sources directes partent sur KSPlayer (`preferredEngineKind` renvoie `.ksplayer`) ; les en-têtes HTTP (Référent, User-Agent, cookies) de la source sont transmis au moteur ;
- en cas d'échec de KSPlayer, AVPlayer est tenté une fois (bascule automatique), puis une erreur claire est affichée ;
- un téléchargement local est détecté avant tout appel réseau par `DownloadManager.localURL(for:)`.

Les fichiers historiques `MPVPlayerEngine.swift` et `MPVCore.swift` sont conservés mais entièrement ignorés à la compilation (`#if canImport(MPVKit)`, paquet non déclaré). Le rendu des sous-titres personnalisés est assuré par une couche SwiftUI superposée aux `SubtitleModel.parts` de KSPlayer.

### 6.2 Pipeline de lecture

1. Résolution de la source : téléchargement local, sinon `initialSources`, sinon `ExtensionManager.videos(for:anime:)`.
2. Choix de la qualité : préférence utilisateur (`auto`, `1080p`, `720p`, `480p`, `360p`) ou sélection manuelle dans la feuille des sources.
3. Reprise : `episode.lastPosition` si le réglage de reprise est actif, au-delà de 5 s et avant 95 % de la durée.
4. Enregistrement de l'entrée d'historique (`LibraryStore.recordHistory`), puis mise à jour de la position (`LibraryStore.updatePlayback` + `updateHistory`) lorsque le moteur est prêt.
5. Marquage « Vu » automatique quand `position / durée >= autoMarkSeenThreshold` (85 % par défaut) : `setEpisodeSeen`, qui synchronise les trackers.
6. Suppression automatique du téléchargement après visionnage si l'option est active (`DownloadManager.setWatched`).
7. À la fin de l'épisode, compte à rebours de 2 s puis épisode suivant de la playlist si la lecture automatique est active ; la fiche propriétaire de l'épisode est résolue via `LibraryStore.anime(id:)` (utile pour les fiches fusionnées).

### 6.3 AniSkip

`Core/Player/AniSkipService.swift` interroge `https://api.aniskip.com/v2/skip-times/{malId}/{episode}` avec les types `op`, `ed`, `mixed-op`, `mixed-ed`, `recap` (un 404 renvoie une liste vide). Si la fiche n'a pas d'identifiant MAL, `resolveMalId(anilistId:title:)` interroge AniList GraphQL (`Media.idMal`). Les intervalles (`SkipInterval`) alimentent un bouton flottant « Passer l'intro / l'outro » et, si les options sont actives, un saut automatique une seule fois par intervalle.

### 6.4 Contrôles, gestes et lecture système

- Contrôles personnalisés : barre supérieure (fermer, titre, épisode, source, sélecteur d'épisode, verrou, PiP, AirPlay), contrôles centraux, barre inférieure (temps, curseur avec bulle de prévisualisation, vitesse, pistes, source, mode d'image, réglages).
- Gestes (`PlayerGestureLayer.swift`) : tap pour afficher / masquer, double-tap ± `doubleTapSeekSeconds`, glissement horizontal pour le seek avec aperçu, glissement vertical gauche pour la luminosité, glissement vertical droit pour le volume système (`MPVolumeView`), appui long pour la vitesse 2×, verrouillage complet des gestes.
- `NowPlayingController.swift` configure `AVAudioSession` en catégorie `.playback`, publie les métadonnées dans `MPNowPlayingInfoCenter` et gère les commandes du centre de contrôle et des écouteurs (`MPRemoteCommandCenter`). Le minuteur d'inactivité est désactivé pendant la lecture si le réglage correspondant est actif.

## 7. Services

### 7.1 Trackers (`Core/Trackers`)

| Fichier | Rôle |
| --- | --- |
| `TrackerManager.swift` | Façade `@MainActor` : comptes, liens, recherche distante, liaison, mise à jour, synchronisation, progression automatique. |
| `TrackerClient.swift` | Protocole client, `TrackerCredentials`, structures de requêtes et jetons. |
| `TrackerOAuthSession.swift` | Session `ASWebAuthenticationSession` (schéma `tachianime`), extraction du code ou du jeton dans la requête ou le fragment. |
| `TrackerHTTP.swift` | Requêtes JSON / formulaire, PKCE (aléa, S256), analyse tolérante des réponses. |
| `KeychainStore.swift` | Stockage des jetons et secrets (`kSecClassGenericPassword`, service `app.tachianime.trackers`). |
| `AniListClient.swift` | OAuth implicite, GraphQL (Viewer, recherche, SaveMediaListEntry, lecture de l'entrée). |
| `MyAnimeListClient.swift` | OAuth code + PKCE `plain`, API v2 (recherche, mise à jour de liste, rafraîchissement). |
| `KitsuClient.swift` | OAuth code, API JSON:API (`/api/edge`), library entries, score `ratingTwenty`. |
| `SimklClient.swift` | OAuth code + PKCE `S256` (client public), API Simkl (recherche, listes, historique). |
| `ShikimoriClient.swift` | OAuth code + PKCE `S256`, API Shikimori (whoami, animes, user_rates). |

Les identifiants client (ID) sont enregistrés dans `UserDefaults` (préfixe `tachianime.tracker.credentials.`), les secrets et jetons dans le trousseau. `syncEpisodeSeen` élève la progression au maximum entre la valeur locale et le numéro de l'épisode, passe le statut à « terminé » lorsque tous les épisodes sont vus et pousse la mise à jour ; les erreurs réseau sont conservées dans `lastError` sans bloquer la lecture.

### 7.2 Téléchargements (`Core/Downloads`)

- **Stockage** : `Application Support/Tachianime/Downloads/items/<sha256(episodeId)>/` avec le fichier vidéo, le dossier `subtitles/` et les segments HLS. La racine est exposée par `DownloadManager.storageDirectory()`.
- **Fichiers directs** : `URLSessionConfiguration.background(withIdentifier: "app.tachianime.downloads")`, tâches de téléchargement avec reprise (`resumeData`), en-têtes personnalisés, déplacement atomique vers le dossier final.
- **HLS** : `HLSDownloader.swift` lit la playlist maître, choisit la variante de plus haut débit, analyse la playlist média (`#EXTINF`, `#EXT-X-KEY` AES-128, `#EXT-X-MAP`, `#EXT-X-BYTERANGE`), télécharge clés, init et segments, déchiffre avec CommonCrypto, écrit `seg_00000.ts` / `.m4s` et un `index.m3u8` local sans chiffrement. Les segments déjà présents sont réutilisés à la reprise. Une playlist maître qui délègue l'audio à une rendition `EXT-X-MEDIA` séparée est refusée avec un message explicite (pas de vidéo muette).
- **Sous-titres** : chaque sous-titre est téléchargé dans `subtitles/`, puis les URL locales remplacent les URL distantes dans l'élément terminé.
- **File d'attente** : deux téléchargements simultanés au maximum, états `queued`, `downloading`, `paused`, `completed`, `failed`, `cancelled`. `NWPathMonitor` applique l'option « Wi-Fi uniquement » et met les téléchargements en attente le cas échéant.
- **Cohérence** : chaque changement d'état est enregistré dans la table `download`, répercute le drapeau `episode.downloaded`, publie les notifications et met à jour l'interface. `BackgroundDownloadAppDelegate.swift` fournit `TachianimeAppDelegate` et `BackgroundSessionRegistry` pour les réveils système.

### 7.3 Sauvegardes (`Core/Backup`)

- `BackupService` assemble un `BackupPayload` (version de format 1) : instantané de la base + réglages (`AppSettings.allValues()`), daté et versionné.
- **JSON** : `Tachianime-AAAAAMMJJ-HHmmss.tachibackup.json` (dates ISO 8601), écrit dans `tmp/TachianimeBackups`.
- **ZIP** : `backup.json`, `manifest.json` (compteurs et horodatage) et `extensions/apk/<id>.apk` via ZIPFoundation.
- **Import** : détection JSON ou ZIP, extraction sûre de `backup.json` (limite de taille, validation du format), `database.restore(payload:replaceExisting: true)`, remplacement des réglages, rechargement des stores. Les pièces jointes invalides ou les versions futures sont refusées avec `BackupError`.
- **iCloud** : `exportBackupToICloud` copie le fichier dans `Documents/Tachianime/Backups` du conteneur ubiquity lorsque `ubiquityIdentityToken` et le conteneur sont disponibles ; sinon `BackupError.iCloudUnavailable` est levée et l'export via la feuille de partage (Fichiers / iCloud Drive) reste la voie de repli. `listICloudBackups` et `deleteICloudBackup` alimentent l'écran de sauvegardes.

## 8. Interface

### 8.1 Navigation

`RootTabView` reproduit l'ordre des cinq onglets de l'application de référence, chacun dans son propre `NavigationStack` :

1. **Bibliothèque** (`books.vertical.fill`) — `LibraryView`, fiche `AnimeDetailView`, fusion, migration en masse, catégories, historique et statistiques.
2. **Mises à jour** (`sparkles`) — `FeedView` (sections agrégées, recherches sauvegardées), point de base de l'écran de mises à jour ; une seconde pression sur l'onglet ouvre `DownloadsView`.
3. **Historique** (`clock.arrow.circlepath`) — `HistoryView` et reprise directe des épisodes.
4. **Explorer** (`safari.fill`) — `BrowseHomeView` → `BrowseScreen` (onglets internes Sources, Flux, Extensions, Migration), `BrowseSourceScreen` (alias `ExtensionBrowseView`), `ExtensionDetailsScreen`, `GlobalSearchScreen` (alias `GlobalSearchView`), `FeedScreen`, `ExtensionStoreView` ; une seconde pression ouvre la recherche globale.
5. **Plus** (`ellipsis.circle.fill`) — `MoreView`, hub vers la file de téléchargement (`DownloadsView`), les catégories, les statistiques, les sauvegardes (`BackupView`), les trackers (`TrackerSettingsView`), l'historique et les paramètres (`SettingsView`) ; une seconde pression ouvre `SettingsView`.

La barre d'onglets reste la barre système : Liquid Glass natif sur iOS 26 avec `.tabBarMinimizeBehavior(.onScrollDown)`, et fond `.ultraThinMaterial` sur iOS 17 à 25. Le lecteur est présenté en plein écran via `.fullScreenCover(item:)` avec `PlaybackRequest` (`PlayerScreen(anime:episode:playlist:)`). La feuille de suivi `TrackingSheetView(anime:)` est présentée depuis la fiche ; la recherche globale peut être ouverte avec une requête ou un genre initial.

### 8.2 Design system et Liquid Glass

`Core/DesignSystem/DesignSystem.swift` fournit `Color(hex:)`, `RemoteImage` (NukeUI `LazyImage`), `GlassCard`, `.glassSurface(cornerRadius:interactive:)`, `PillBadge`, `TagChip`, `SectionHeader`, `AppEmptyState`, `TachianimeBackground`, ainsi que des styles de boutons et retours haptiques.

- Sur iOS 26 et plus, `.glassSurface` applique `glassEffect(.regular, in:)` (et `.interactive()` pour les contrôles) et la barre d'onglets utilise `.tabBarMinimizeBehavior(.onScrollDown)`.
- Sur iOS 17 à 25, les mêmes composants utilisent `.ultraThinMaterial`, des contours fins et des coins continus.
- La barre d'onglets reste la barre système : pas de barre personnalisée, donc Liquid Glass natif sur iOS 26 et fond `.ultraThinMaterial` sur iOS 17 à 25.

### 8.3 Thème dynamique

`Features/Artwork/ArtworkTheme.swift` télécharge l'image de couverture, la réduit, échantillonne ses pixels et applique un k-means pour extraire `ArtworkPalette` (primaire, secondaire, fond). `ArtworkThemeLoader` met en cache les palettes par URL. `AnimeDetailView` teinte l'en-tête, le fond et les boutons lorsque `dynamicThemeEnabled` est actif, avec repli sur la couleur d'accentuation.

### 8.4 Réglages

Les réglages sont accessibles depuis l'onglet **Plus** (`MoreView` → `SettingsView`) ; `SettingsView` regroupe aussi les liens vers `TrackerSettingsView`, `BackupView`, `HistoryView` et `StatisticsView`. `AppSettings` centralise : apparence (thème, accent, thème dynamique, colonnes, badges), lecture (seuil de visionnage, reprise, AniSkip, saut auto intro/outro, épisode suivant, vitesse, mode d'image, gestes, double-tap, qualité préférée, écran allumé), contenu (masquer NSFW, actualisation du feed), téléchargements (Wi-Fi uniquement, suppression après visionnage), trackers (synchro auto) et données (sauvegardes, historique, statistiques, réinitialisation). Toutes les clés sont exportées dans les sauvegardes.

## 9. Flux de données clés

**Ajouter un animé à la bibliothèque**

```
AnimeDetailView → ExtensionManager.details(for:) → LibraryStore.addToLibrary(_:)
  → AppDatabase.saveAnime → LibraryStore.reload → .tachianimeLibraryDidChange
ExtensionManager.episodes(for:) → LibraryStore.saveEpisodes(_:for:) → épisodes en base
```

**Installer une extension APK**

```
ExtensionsTabView → ExtensionReposView → ExtensionManager.addRepository / refreshRepository
  → GET index.min.json → cache repositoryIndex → liste des extensions (pkg, apk, version, sources)
ExtensionsTabView → ExtensionManager.install(extension:repositoryURL:)
  → téléchargement APK + SHA-256 → ExtensionRuntime.validate(apkData:expectedId:)
  → ZIP → classes*.dex → traduction DEX→.class unique (DexToClass, JAR en cache dans le dossier de l'extension)
  → bjvm (VM JVM C, runtime Kotlin officiel) + stubs natifs → shims natifs Swift
  → découverte de la source + getFilterList / métadonnées → DalvikExtensionStorage.saveAPK
  → AppDatabase.saveExtension → .tachianimeExtensionsDidChange
SourcesTabView → BrowseSourceScreen → ExtensionManager.popular / latest / search / details / episodes / videos
  → JvmExtensionRuntime (session bjvm, file série) → réponse JSON → vues SwiftUI → lecteur avec en-têtes HTTP
```

**Lire un épisode**

```
Bouton épisode → PlaybackRequest → PlayerScreen
  → DownloadManager.localURL(for:) ?: ExtensionManager.videos(for:anime:)
  → flux torrent ? TorrentStreamService (LibTorrentSPM) → KSPlayer (repli AVPlayer) → lecture
  → LibraryStore.recordHistory puis updatePlayback + updateHistory (moteur prêt)
  → seuil atteint : LibraryStore.setEpisodeSeen → TrackerManager.syncEpisodeSeen → API du tracker
```

**Télécharger un épisode**

```
EpisodeListView → ExtensionManager.videos → DownloadManager.pickBestSource
  → DownloadManager.enqueue → file (max 2) → URLSession background ou HLSDownloader
  → item complété → table download + episode.downloaded = true → .tachianimeDownloadsDidChange
```

**Sauvegarder / restaurer**

```
BackupView → BackupService.exportBackup(format:) → AppDatabase.snapshotForBackup + AppSettings.allValues
  → JSON ou ZIP → feuille de partage / iCloud
BackupView → fileImporter → BackupService.importBackup(from:)
  → AppDatabase.restore → AppSettings.replaceAll → rechargement des stores
```

**Migrer une bibliothèque**

```
MassMigrationView → LibraryStore.migrationCandidates(from:to:)
  → ExtensionManager.search (source cible) → TitleMatcher → candidats (seuil 55 %)
  → LibraryStore.migrate(sélection) → fiches + épisodes + progression + liens de tracking
```

## 10. Concurrence et mémoire

- **Thread principal** : SwiftUI, `@MainActor` (`AppEnvironment`, stores, `ExtensionManager`, `TrackerManager`, `DownloadManager`, `BackupService`, `PlayerViewModel`, `HeadlessWebView`). Aucun appel bloquant (sémaphore, attente réseau, bytecode Dalvik) n'y est effectué.
- **Runtime d'extension** : file série par extension ; le pont natif bloque cette file pendant les opérations synchrones (réseau, WebView, crypto). Les shims WebView basculent sur le `@MainActor` pour le WKWebView headless et, si nécessaire, pour la feuille interactive (`WebViewBridgeController`), puis renvoient le résultat à la file d'origine.
- **Moteur JVM (bjvm)** : une file série par extension possède sa propre session C11 (non thread-safe) qui exécute le JAR fusionné multi-DEX. Les appels natifs réseau (`URLSession`) et WebView (bascule `@MainActor` via `PlatformWebSupport`) bloquent cette file uniquement. Les sessions sont invalidées et libérées à la désinstallation ou à la mise à jour.
- **Réseau** : `URLSession` asynchrone avec délais explicites (30 s par défaut pour les extensions, 20 s pour les trackers). Les appels de catalogue multiples utilisent des groupes de tâches.
- **Téléchargements** : délégués `URLSession` sur file système, remontée vers `@MainActor` par `Task { @MainActor in ... }` ; `HLSDownloader` est isolé et vérifie l'annulation entre les segments.
- **Lecteur** : `PlayerViewModel` pilote KSPlayer (moteur principal) et AVPlayer (repli) sur le thread principal ; les rappels de KSPlayer repassent sur le thread principal. `TorrentStreamService` héberge un serveur HTTP local sur `127.0.0.1` et libère session, handle et fichiers à l'annulation.
- **Images** : cache mémoire et disque géré par Nuke (`ImagePipeline.shared`), palettes d'art mises en cache en mémoire.

## 11. Sécurité, limites et points d'attention

- **Extensions** : le bytecode Dalvik des APK est traduit en classes JVM standard puis exécuté dans une VM JVM C isolée du système (`bjvm`, interpréteur pur sans JIT ni pages exécutables) ; aucun moteur JavaScript n'est embarqué. Les shims natifs n'exposent que les requêtes réseau, l'analyse HTML, la cryptographie, la WebView (silencieuse puis interactive), les préférences et le stockage de l'archive. Aucun accès arbitraire au système de fichiers ni aux jetons n'est offert aux extensions. N'installez que des dépôts de confiance. Les empreintes SHA-256 des APK sont vérifiées lorsqu'elles sont fournies.
- **Limites du moteur JVM (bjvm)** : pas de ramasse-miettes, profondeur d'appel bornée, pas de lecture du manifeste binaire Android (le paquet et la version proviennent de l'index du dépôt et les sources sont découvertes dans les DEX), coroutines réellement suspendues signalées par une erreur explicite, décodage typé `kotlinx.serialization` limité aux arbres JSON. Les tests sur appareil avec des dépôts réels restent nécessaires.
- **ATS** : `NSAllowsArbitraryLoads` est activé pour permettre aux sources de streaming en HTTP et aux WebView de fonctionner ; les dépôts devraient privilégier HTTPS.
- **Trackers** : les jetons ne quittent jamais l'appareil et ne sont pas exportés. Les identifiants OAuth sont fournis par l'utilisateur ; Tachianime n'embarque aucun secret. Certains fournisseurs (Kitsu notamment) peuvent refuser l'autorisation des clients publics : l'erreur de l'API est remontée telle quelle.
- **Licences des moteurs** : `KSPlayer` 2.3.4 et `FFmpegKit` (kingslay) sont publiés sous GPL v3 ; `LibTorrentSMP` ne déclare pas de fichier de licence ; `OpenSSL-Package` (OpenSSL 3.6.5) est sous Apache 2.0. Toute redistribution du binaire doit respecter ces conditions (voir `docs/BUILD.md`, section 8).
- **iCloud** : l'écriture directe dans le conteneur ubiquity nécessite un entitlement iCloud et une signature avec un compte développeur. L'IPA non signé ne l'inclut pas ; l'export via la feuille de partage vers iCloud Drive reste fonctionnel.
- **Sessions d'arrière-plan** : `TachianimeAppDelegate` est branché dans la coquille via `@UIApplicationDelegateAdaptor(TachianimeAppDelegate.self)` dans `Tachianime/TachianimeApp.swift` ; il enregistre les gestionnaires de fin d'événements de session pour que le système les transmette au réveil.
- **Vérification** : le dépôt est compilé par le workflow GitHub Actions (`macos-26-intel`, SDK iPhoneOS 26+, Release, sans signature). Les tests sur appareil restent nécessaires pour valider le rendu KSPlayer/AVPlayer, le streaming torrent, le PiP, AirPlay, les défis WebView et les flux OAuth réels.

## 12. Reproductibilité

- `project.yml` (XcodeGen) décrit la cible, l'Info.plist généré, les réglages, le bridging header C ↔ Swift (`SWIFT_OBJC_BRIDGING_HEADER`) et un schéma partagé `Tachianime` utilisé par `xcodebuild`.
- `TachianimeKit/Package.swift` épingle les dépendances SPM (GRDB 7+, Nuke 13+, SwiftSoup 2.8+, Kanna 6+, ZIPFoundation 0.9.19+, SwiftProtobuf 1.28+, Alamofire exactement 5.10.2, CryptoSwift 1.8+, UIImageColors 2+, KeychainAccess 4.2+, KSPlayer exactement 2.3.4, LibTorrentSMP révision `563fa5cf`, OpenSSL-Package exactement 3.6.5000 pour `OpenSSL.framework` embarqué avec `LibTorrent.framework`) et déclare la cible C11 `CDalvikVM` (en-tête public `include/CDalvikVM.h`), dépendance de `TachianimeKit`. `project.yml` ajoute la cible statique `BjvmEngine` (`Vendor/bjvm/vm`, `vm/wasm`, `natives/share`, `vendor/stb_ds.c`, `bridge/tjvm_bridge.c`, `-std=gnu2x`, `libz.tbd`) et copie le dossier `Resources/JvmRuntime` dans le bundle de l'application.
- Aucun `.xcodeproj` n'est versionné : il est régénéré à chaque build. `Tachianime/Info.plist` est généré par XcodeGen.
- `tools/validate_repo.py` vérifie l'identité du projet (fichiers Swift, C, docs et workflow), la validité des JSON, l'absence de marqueurs inachevés, les doublons de déclarations de types, l'équilibre des délimiteurs Swift, la présence des sources C/Dalvik et des shims, les jetons du projet, du paquet et du workflow, ainsi que l'absence de dépôt embarqué, de script JavaScript ou de moteur JavaScriptCore dans le paquet.
- Le workflow GitHub Actions télécharge le runtime (`scripts/fetch_jvm_runtime.sh`), exécute les auto-tests du moteur (`tools/bjvm_selftest`, `tools/dex_to_class_selftest`, `tools/jvm_backend_selftest`, `tools/dalvik_selftest/parser_selftest.c`) et le test de fumée sur extensions réelles (`tools/apk_e2e/real_apk_e2e.py` : chargement, instanciation, `getFilterList()` et requête populaire sur deux APK publics) avant la compilation Xcode.
