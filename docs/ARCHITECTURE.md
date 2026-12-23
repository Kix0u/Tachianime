# Architecture de Tachianime

Ce document décrit l'organisation interne de l'application : couches, base de données, moteur d'extensions, lecteur vidéo, services et flux de données.

## 1. Principes

- **100 % local** : aucune API interne, aucun serveur, aucun compte Tachianime. L'application parle uniquement aux sources choisies par l'utilisateur (extensions) et à quelques API publiques optionnelles (AniSkip, AniList, Jikan, services de tracking).
- **Un seul module de code** : tout le code applicatif est compilé dans le module Swift Package `TachianimeKit`. La cible Xcode `Tachianime` ne contient que `TachianimeApp.swift` et le catalogue d'assets (icône, couleur d'accentuation, fond de lancement).
- **État observable sur le thread principal** : les stores et services exposés à SwiftUI sont des `ObservableObject` annotés `@MainActor`. Les calculs lourds (réseau, JavaScript, décodage, fichiers) s'exécutent hors du thread principal.
- **iOS 17 minimum, iOS 26 prêt** : les API récentes (Liquid Glass, `tabBarMinimizeBehavior`) sont isolées derrière `if #available(iOS 26.0, *)`. Les vues utilisent sinon des matériaux translucides classiques.
- **Pas de backend, pas de magie** : chaque écran est alimenté par un service du contrat `docs/CONTRACTS.md` (document interne de conception). Les modèles partagés vivent dans `Core/Models`.
- **Indépendance** : Tachianime est un projet autonome ; aucune dédicace, mention ou crédit à une autre application n'apparaît dans l'interface, le code ou le README. Seule référence externe conservée, à titre technique pour l'alignement fonctionnel du format d'extensions et de l'API des sources : https://github.com/komikku-app/anikku.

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
          │  (GRDB + UI)  │ │(JSC+Dalvik)  │ │(OAuth2)   │ │(URLSession+HLS)│
          └───────┬───────┘ └───────┬──────┘ └─────┬─────┘ └───────┬───────┘
                  │                 │              │               │
          ┌───────▼─────────────────▼──────────────▼───────────────▼───────┐
          │                     AppDatabase (GRDB / SQLite WAL)            │
          └───────────────────────────────┬───────────────────────────────┘
                                          │
          ┌───────────────────────────────▼───────────────────────────────┐
          │  Disque : Application Support/Tachianime/ (SQLite, Downloads, APK) │
          │  Trousseau iOS : jetons et secrets des trackers               │
          │  Bundle du module : dépôt d'extensions embarqué + assets      │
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

`TachianimeRootView` crée `AppEnvironment` (`@StateObject`), l'injecte dans l'environnement SwiftUI, applique le thème (`preferredColorScheme`) et la teinte d'accentuation (`Color(hex: settings.accentHex)`), puis lance `await env.bootstrap()` dans `.task`. Le bootstrap charge les trackers, la bibliothèque et les téléchargements, enregistre le dépôt d'extensions embarqué, installe les deux extensions de démonstration au premier lancement, puis recharge les vues.

Les stores publient leurs changements via `@Published` et, pour les modifications issues d'un autre service, via `NotificationCenter` :

| Notification | Émetteur | Consommateurs |
| --- | --- | --- |
| `.tachianimeLibraryDidChange` | `LibraryStore`, `DownloadManager`, restauration | Bibliothèque, fiches, widgets internes |
| `.tachianimeDownloadsDidChange` | `DownloadManager`, `BackupService` | `DownloadsView` |
| `.tachianimeExtensionsDidChange` | `ExtensionManager` | `BrowseHomeView`, gestionnaire d'extensions |
| `.tachianimeTrackersDidChange` | `TrackerManager` | fiches, feuille de suivi |
| `.tachianimeHistoryDidChange` | `LibraryStore` | historique, statistiques |

## 4. Couche de données

### 4.1 SQLite avec GRDB

`Core/Database/AppDatabase.swift` encapsule un `DatabaseQueue` GRDB 7, avec clés étrangères activées et journalisation WAL. Les migrations sont définies dans `Migrations.swift` (`DatabaseMigrator`, migrations `v1_initial` et `v2_dalvik_extensions`). La migration `v2_dalvik_extensions` est additive : elle ajoute les colonnes `kind`, `packageName`, `apkPath`, `versionCode` et `sources` à `extension`, crée la table `repositoryIndex` (cache des index de dépôts) et l'index `extension_kind`, sans modifier les données existantes (les extensions JavaScript historiques reçoivent `kind = javascript` par défaut). Les modèles Codable de `Core/Models` servent de records via `RecordConformances.swift`.

| Table | Clé | Contenu |
| --- | --- | --- |
| `anime` | `id` (`sourceId\|url`) | Métadonnées de l'animé, état de bibliothèque (`inLibrary`, `favorite`, `pinned`, `categoryId`, `mergedInto`, `dateAdded`, `lastUpdated`), identifiants MAL/AniList, couverture personnalisée. |
| `episode` | `id` (`animeId\|url`) | Numéro, titre, groupe, date, filler, `seen`, `lastSeenAt`, `lastPosition`, `duration`, `downloaded`, favori, ordre. |
| `category` | `id` auto | Nom, ordre de tri, catégorie par défaut (« Par défaut » créée par la migration). |
| `history` | `id` auto | Anime, épisode, titres, numéro, source, vignette, date, position, durée. |
| `extension` | `id` | Métadonnées d'extension installée : genre (`javascript` ou `apk`), paquet, code JavaScript ou chemin relatif de l'APK, version et code de version, langue, NSFW, sources déclarées, dépôt d'origine, activation. |
| `extensionPreference` | (`extensionId`, `key`) | Préférences JSON propres à chaque extension (écran de préférences natif des APK ou pont `preferences` des scripts). |
| `repository` | `url` | Dépôts ajoutés (URL, nom, drapeau embarqué, dernière actualisation). |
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
| `Core/Extensions/ExtensionManager.swift` | Façade `@MainActor` : dépôts, installation, cycle de vie, cache des définitions et filtres, catalogue, recherche globale, feed, recherches sauvegardées, recommandations. |
| `Core/Extensions/ExtensionRuntime.swift` | Façade d'exécution commune aux deux moteurs : sélection JavaScript/Dalvik selon le type d'extension, métadonnées, validation d'APK, champs de préférences, invalidation et élagage du cache. |
| `Core/Extensions/Dalvik/DalvikRuntime.swift` | Sessions Dalvik paresseuses par extension (file série dédiée), validation d'APK, métadonnées et filtres. |
| `Core/Extensions/Dalvik/DalvikSession.swift` | Cycle d'une session Dalvik : chargement de l'APK, extraction des DEX, découverte des sources, invocation des hooks (populaires, derniers, recherche, fiche, épisodes, vidéos), lecture des filtres et de l'écran de préférences. |
| `Core/Extensions/Dalvik/DalvikApkExtractor.swift` | Lecture ZIP de l'APK et extraction des `classes.dex` / `classesN.dex` avec contrôles de taille. |
| `Core/Extensions/Dalvik/DalvikExtensionStorage.swift` | Stockage des APK sous `Application Support/Tachianime/Extensions/<id>/<version>.apk`, chemins relatifs et suppression. |
| `Core/Extensions/Dalvik/ExtensionSourceShims.swift` | Shims des classes de source : modèles, filtres, requêtes HTTP par défaut, extraction HTML, écran de préférences. |
| `Core/Extensions/Dalvik/Shims/*.swift` | Shims natifs iOS : six fichiers `Lang*` (Java/Kotlin/collections/Jsoup) et six fichiers `Platform*` (`okhttp3`, WebView, préférences, JSON, WebSupport WKWebView). |
| `TachianimeKit/Sources/CDalvikVM/` | Bibliothèque C11 : `CDalvikVM.h` (API publique), `dex_parser.c` (format DEX), `dalvik_vm.c` (VM, registres, exceptions, champs statiques), `dalvik_interp.c` (interpréteur d'opcodes, dispatch natif). |
| `Core/Extensions/HTMLBridge.swift` | Objets DOM exposés à JavaScript, adossés à SwiftSoup (`select`, `selectFirst`, `text`, `ownText`, `html`, `attr`, `hasAttr`, `hasClass`, `abs:`). |
| `Core/Extensions/HeadlessWebView.swift` | `WKWebView` invisible sur le `@MainActor` : chargement, détection des défis (Cloudflare, interstitiels), attente d'une condition `waitFor`, extraction HTML / URL / cookies / User-Agent, synchronisation des cookies avec `HTTPCookieStorage`. |
| `Core/Extensions/ExtensionRepositoryService.swift` | Résolution des URL de scripts et d'APK (absolue, relative à l'index, `bundled://`), téléchargement, vérification SHA-256, lecture des ressources `Bundle.module`. |
| `Core/Extensions/RecommendationsService.swift` | Recommandations communautaires : AniList GraphQL (`Media.recommendations`) et Jikan v4 (`/anime/{malId}/recommendations`). |

### 5.2 Exécution

- Chaque extension possède un contexte JavaScriptCore créé à la demande et utilisé sur une **file série d'arrière-plan**. Plusieurs appels à la même extension sont donc sérialisés ; deux extensions différentes peuvent travailler en parallèle.
- Les fonctions JS (popular, latest, search, details, episodes, videos, recommendations) sont **synchrones**. Le pont natif bloque la file de l'extension pendant l'appel réseau ou WebView, jamais le thread principal.
- `webview.solve` exécute la WebView sur le `@MainActor` pendant que la file de l'extension attend le résultat. Les cookies de `WKWebsiteDataStore.default()` sont recopiés dans le stockage HTTP partagé pour que les appels `http.*` suivants les envoient.
- Les valeurs échangées sont sérialisées en JSON puis décodées vers les DTO de `Core/Models/ExtensionModels.swift` (`AnimeDTO`, `EpisodeDTO`, `VideoSource`, `FilterDefinition`, `AnimePageDTO`). Les décodeurs tolèrent les champs manquants, les nombres sous forme de chaînes, les genres en tableau ou séparés par des virgules et les statuts aux libellés variés.
- Les erreurs JavaScript, réseau ou de décodage sont converties en `ExtensionError` avec un message en français affiché dans l'interface.

**Moteur Dalvik (APK/DEX)**

- Une extension APK est identifiée par son paquet ; chaque session charge l'archive `.apk`, en extrait les fichiers `classes.dex` et `classesN.dex`, puis crée la `DalvikVM` C11 et enregistre les shims natifs (plateforme, langage, classes de source) avant de charger les DEX.
- La VM découvre une fabrique de sources (`createSources`) ou, à défaut, une classe concrète dérivant de la classe de base des sources. Les classes, méthodes et signatures sont indexées depuis les tables DEX pour le dispatch et l'instanciation.
- Chaque appel (populaires, derniers, recherche, fiche, épisodes, vidéos) s'exécute de façon synchrone sur la file série de l'extension : la VM n'est jamais partagée entre threads. Les opérations réseau et WebView bloquent cette file uniquement, jamais le thread principal.
- Le bytecode n'a pas de ramasse-miettes : les objets restent vivants jusqu'à la destruction de la session. Les exceptions Dalvik sont converties en `ExtensionError.dalvik` avec un message lisible.
- `getFilterList()` construit les définitions de filtres (groupes, texte, cases, tri-état, listes, multi-sélection, tri, en-têtes, séparateurs) rendues par `ExtensionFilterSheet`. `setupPreferenceScreen(...)` alimente `ExtensionPreferenceField` et le formulaire SwiftUI `ExtensionPreferencesView` ; les valeurs sont stockées dans `extensionPreference` via `setPreference(extensionId:key:value:)`.
- Limites explicites : les sources qui suspendent réellement une coroutine haut niveau (`COROUTINE_SUSPENDED`) renvoient une erreur claire ; le décodage générique typé de `kotlinx.serialization` n'est pas pris en charge (les arbres JSON le sont) ; `ResponseBody.byteStream` / `source` et `URL.openConnection` ne sont pas émulés.

### 5.3 Dépôts et installation

- Le dépôt embarqué (`bundled://tachianime-demo-repo`) est décrit par `Resources/ExtensionRepo/index.min.json` ; ses scripts `openarchive.js` et `blenderopen.js` sont résolus depuis le bundle SPM (`Bundle.module`), avec prise en charge des ressources aplaties ou non par SwiftPM.
- Un dépôt distant est un fichier `index.min.json`. Tachianime accepte le format objet historique (`name`, `version`, `extensions[]` avec `id`, `name`, `version`, `lang`, `nsfw`, `icon`, `summary`, `script`, `sha256` facultatif) et le format tableau des dépôts APK (`pkg`, `apk`, `version`, `code`, `lang`, `nsfw`, `sources[]`). Le contenu de l'index est mis en cache dans `repositoryIndex` et sert de repli hors ligne si le téléchargement échoue.
- Les URL de scripts et d'APK relatives sont résolues par rapport à l'URL de l'index (`ExtensionRepositoryService.resolveAPKURL`).
- Installation JavaScript : téléchargement du script, vérification SHA-256 éventuelle, validation dans un contexte temporaire (`registerExtension`), enregistrement en base.
- Installation APK : téléchargement de l'archive (taille contrôlée), extraction/validation des DEX et découverte des sources dans une session temporaire (`DalvikRuntime.validate`), écriture de l'APK sous `Application Support/Tachianime/Extensions/<id>/<version>.apk`, enregistrement du record complet (`kind = apk`, paquet, version, sources, chemin d'APK). En cas d'échec, le fichier et le record sont nettoyés. Une extension APK peut déclarer plusieurs sources dans le même paquet ; la première est utilisée par défaut.
- Mise à jour : téléchargement à nouveau, remplacement de l'APK et invalidation de la session ; les préférences sont conservées. Désinstallation : suppression du record, des préférences et du dossier de l'extension.
- Le format complet et l'API des deux moteurs sont documentés dans [EXTENSIONS.md](EXTENSIONS.md).

### 5.4 Fonctions d'agrégation

- `globalSearch` interroge toutes les extensions actives en parallèle (groupe de tâches), conserve l'ordre d'installation et place les erreurs éventuelles dans `GlobalSearchGroup.errorMessage`.
- `feedSections` construit une section par recherche sauvegardée plus une section « Dernières sorties » par extension active, avec déduplication.
- `allRecommendations` combine les suggestions de la source (`recommendations(anime)` de l'extension) et les recommandations AniList / Jikan.
- Les extensions marquées NSFW sont masquées dans la recherche globale et le feed lorsque le réglage « Masquer le contenu NSFW » est actif.

### 5.5 Extensions de démonstration

1. **Open Toon Archive** — l'API publique d'Internet Archive (`advancedsearch.php`, `/metadata/{id}`, `/download/{id}/{fichier}`) fournit des films d'animation du domaine public. Les fichiers vidéo d'un même film sont regroupés en sources de qualités différentes ; les sous-titres détectés sont associés.
2. **Blender Open Movies** — catalogue statique de huit films d'animation libres, avec plusieurs qualités, formats MP4/MOV/MKV/WebM, un flux HLS de démonstration, des bandes-annonces comme épisodes secondaires et des recommandations internes.

Les URL de démonstration ont été vérifiées (réponses HTTP 206 sur les médias) et les scripts sont validés par `node --check` ainsi que par un banc d'essai Node reproduisant le pont natif.

## 6. Lecteur vidéo

### 6.1 Double moteur

`Core/Player/PlayerEngine.swift` définit le protocole `PlayerEngine` (`@MainActor`) : chargement, lecture / pause, seek, vitesse, mode d'image, pistes audio et sous-titres, Picture-in-Picture, rappels de temps, d'état et d'erreur.

| Moteur | Fichiers | Technologies | Cas d'usage |
| --- | --- | --- | --- |
| AVPlayer | `AVPlayerEngine.swift` | `AVPlayer`, `AVPlayerLayer`, `AVPictureInPictureController`, `AVRoutePickerView`, `AVMediaSelectionGroup` | HLS `.m3u8`, MP4, MOV, M4V, TS ; PiP natif, AirPlay, sous-titres VTT et SRT convertis en WebVTT. |
| MPV | `MPVPlayerEngine.swift`, `MPVCore.swift` | MPVKit (`Libmpv`), FFmpeg, libass, `CAMetalLayer`, VideoToolbox, MoltenVK | MKV, WebM, OGV, conteneurs exotiques, sous-titres `.ass` / `.ssa` animés, secours si AVPlayer échoue. |

Règles de sélection (dans `PlayerViewModel`) :

- un flux HLS (streaming), MP4, MOV, M4V ou TS sans sous-titre ASS part sur AVPlayer ;
- un MKV, WebM, un type inconnu, une playlist HLS téléchargée localement (`file://…/index.m3u8`) ou une demande de sous-titre ASS part sur MPV ;
- en cas d'échec du moteur initial, l'autre moteur est tenté une fois (bascule automatique), puis une erreur claire est affichée ;
- un téléchargement local est détecté avant tout appel réseau par `DownloadManager.localURL(for:)`.

Le moteur MPV est configuré avec `vo=gpu-next`, `gpu-api=vulkan`, `gpu-context=moltenvk`, `hwdec=videotoolbox`, `subs-match-os-language=yes`, `subs-fallback=yes`, `keep-open=yes`. Les en-têtes HTTP de la source sont transmis par `http-header-fields`, la position de départ par `start`, les pistes sont choisies par `aid` / `sid`, et les sous-titres externes sont ajoutés par `sub-add`. Tous les appels libmpv sont sérialisés sur une file dédiée ; la destruction passe par `mpv_terminate_destroy`.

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

### 7.1 Trackers (`Core/Services/Trackers`)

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

### 7.2 Téléchargements (`Core/Services/Downloads`)

- **Stockage** : `Application Support/Tachianime/Downloads/items/<sha256(episodeId)>/` avec le fichier vidéo, le dossier `subtitles/` et les segments HLS. La racine est exposée par `DownloadManager.storageDirectory()`.
- **Fichiers directs** : `URLSessionConfiguration.background(withIdentifier: "app.tachianime.downloads")`, tâches de téléchargement avec reprise (`resumeData`), en-têtes personnalisés, déplacement atomique vers le dossier final.
- **HLS** : `HLSDownloader.swift` lit la playlist maître, choisit la variante de plus haut débit, analyse la playlist média (`#EXTINF`, `#EXT-X-KEY` AES-128, `#EXT-X-MAP`, `#EXT-X-BYTERANGE`), télécharge clés, init et segments, déchiffre avec CommonCrypto, écrit `seg_00000.ts` / `.m4s` et un `index.m3u8` local sans chiffrement. Les segments déjà présents sont réutilisés à la reprise. Une playlist maître qui délègue l'audio à une rendition `EXT-X-MEDIA` séparée est refusée avec un message explicite (pas de vidéo muette).
- **Sous-titres** : chaque sous-titre est téléchargé dans `subtitles/`, puis les URL locales remplacent les URL distantes dans l'élément terminé.
- **File d'attente** : deux téléchargements simultanés au maximum, états `queued`, `downloading`, `paused`, `completed`, `failed`, `cancelled`. `NWPathMonitor` applique l'option « Wi-Fi uniquement » et met les téléchargements en attente le cas échéant.
- **Cohérence** : chaque changement d'état est enregistré dans la table `download`, répercute le drapeau `episode.downloaded`, publie les notifications et met à jour l'interface. `BackgroundDownloadAppDelegate.swift` fournit `TachianimeAppDelegate` et `BackgroundSessionRegistry` pour les réveils système.

### 7.3 Sauvegardes (`Core/Services/Backup`)

- `BackupService` assemble un `BackupPayload` (version de format 1) : instantané de la base + réglages (`AppSettings.allValues()`), daté et versionné.
- **JSON** : `Tachianime-AAAAAMMJJ-HHmmss.tachibackup.json` (dates ISO 8601), écrit dans `tmp/TachianimeBackups`.
- **ZIP** : `backup.json`, `manifest.json` (compteurs et horodatage) et `extensions/<id>.js` via ZIPFoundation.
- **Import** : détection JSON ou ZIP, extraction sûre de `backup.json` (limite de taille, validation du format), `database.restore(payload:replaceExisting: true)`, remplacement des réglages, rechargement des stores. Les pièces jointes invalides ou les versions futures sont refusées avec `BackupError`.
- **iCloud** : `exportBackupToICloud` copie le fichier dans `Documents/Tachianime/Backups` du conteneur ubiquity lorsque `ubiquityIdentityToken` et le conteneur sont disponibles ; sinon `BackupError.iCloudUnavailable` est levée et l'export via la feuille de partage (Fichiers / iCloud Drive) reste la voie de repli. `listICloudBackups` et `deleteICloudBackup` alimentent l'écran de sauvegardes.

## 8. Interface

### 8.1 Navigation

`RootTabView` reproduit l'ordre des cinq onglets de l'application de référence, chacun dans son propre `NavigationStack` :

1. **Bibliothèque** (`books.vertical.fill`) — `LibraryView`, fiche `AnimeDetailView`, fusion, migration en masse, catégories, historique et statistiques.
2. **Mises à jour** (`sparkles`) — `FeedView` (sections agrégées, recherches sauvegardées), point de base de l'écran de mises à jour ; une seconde pression sur l'onglet ouvre `DownloadsView`.
3. **Historique** (`clock.arrow.circlepath`) — `HistoryView` et reprise directe des épisodes.
4. **Explorer** (`safari.fill`) — `BrowseHomeView`, `ExtensionBrowseView`, `ExtensionStoreView`, `GlobalSearchView` ; une seconde pression ouvre la recherche globale.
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
ExtensionStoreView (URL de dépôt) → ExtensionManager.addRepository / refreshRepository
  → GET index.min.json → cache repositoryIndex → liste des extensions (pkg, apk, version, sources)
ExtensionManager.installAPK → ExtensionRuntime.validateAPK
  → Archive ZIP → classes*.dex → CDalvikVM (parse DEX + VM) → shims natifs
  → découverte de la source + getFilterList / métadonnées → DalvikExtensionStorage.saveAPK
  → AppDatabase.saveExtension → .tachianimeExtensionsDidChange
ExtensionBrowseView → ExtensionManager.popular / search / details / episodes / videos
  → DalvikSession (file série) → réponse JSON → vues SwiftUI → lecteur avec en-têtes HTTP
```

**Lire un épisode**

```
Bouton épisode → PlaybackRequest → PlayerScreen
  → DownloadManager.localURL(for:) ?: ExtensionManager.videos(for:anime:)
  → PlayerViewModel choisit AVPlayer ou MPV → lecture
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

- **Thread principal** : SwiftUI, `@MainActor` (`AppEnvironment`, stores, `ExtensionManager`, `TrackerManager`, `DownloadManager`, `BackupService`, `PlayerViewModel`, `HeadlessWebView`). Aucun appel bloquant (sémaphore, attente réseau, JavaScript) n'y est effectué.
- **Runtime d'extension** : file série par extension ; le pont natif bloque cette file pendant les opérations synchrones. `webview.solve` bascule sur le `@MainActor` pour WKWebView et renvoie le résultat à la file d'origine.
- **Moteur Dalvik** : une file série par extension possède sa propre VM C11 (non thread-safe). Les appels natifs réseau (`URLSession`) et WebView (bascule `@MainActor` via `PlatformWebSupport`) bloquent cette file uniquement. Les sessions sont invalidées et libérées à la désinstallation ou à la mise à jour.
- **Réseau** : `URLSession` asynchrone avec délais explicites (30 s par défaut pour les extensions, 20 s pour les trackers). Les appels de catalogue multiples utilisent des groupes de tâches.
- **Téléchargements** : délégués `URLSession` sur file système, remontée vers `@MainActor` par `Task { @MainActor in ... }` ; `HLSDownloader` est isolé et vérifie l'annulation entre les segments.
- **MPV** : toutes les commandes et la boucle d'événements sont sérialisées sur une file dédiée ; les rappels vers l'interface repassent sur le thread principal. La destruction libère le handle et la couche Metal.
- **Images** : cache mémoire et disque géré par Nuke (`ImagePipeline.shared`), palettes d'art mises en cache en mémoire.

## 11. Sécurité, limites et points d'attention

- **Extensions** : le code JavaScript s'exécute dans JavaScriptCore et le bytecode Dalvik des APK dans un interpréteur C11 isolé du système ; les shims natifs n'exposent que les requêtes réseau, l'analyse HTML, la WebView invisible, les préférences et le stockage de l'archive. Aucun accès arbitraire au système de fichiers ni aux jetons n'est offert aux extensions. N'installez que des dépôts de confiance. Les empreintes SHA-256 des index sont vérifiées lorsqu'elles sont fournies.
- **Limites du moteur Dalvik** : pas de ramasse-miettes, profondeur d'appel bornée, pas de lecture du manifeste binaire Android (le paquet provient de l'index du dépôt et les sources sont découvertes dans les DEX), pas de coroutines réellement suspendues, décodage typé `kotlinx.serialization` limité aux arbres JSON. Les tests sur appareil avec des dépôts réels restent nécessaires.
- **ATS** : `NSAllowsArbitraryLoads` est activé pour permettre aux sources de streaming en HTTP et aux WebView de fonctionner ; les dépôts et scripts devraient privilégier HTTPS.
- **Trackers** : les jetons ne quittent jamais l'appareil et ne sont pas exportés. Les identifiants OAuth sont fournis par l'utilisateur ; Tachianime n'embarque aucun secret. Certains fournisseurs (Kitsu notamment) peuvent refuser l'autorisation des clients publics : l'erreur de l'API est remontée telle quelle.
- **MPVKit** : le produit `MPVKit` est distribué sous LGPL v3 et embarque libmpv, FFmpeg et libass. Toute redistribution de l'application doit respecter cette licence (voir la documentation de la dépendance). Le produit `MPVKit-GPL` n'est pas utilisé.
- **iCloud** : l'écriture directe dans le conteneur ubiquity nécessite un entitlement iCloud et une signature avec un compte développeur. L'IPA non signé ne l'inclut pas ; l'export via la feuille de partage vers iCloud Drive reste fonctionnel.
- **Sessions d'arrière-plan** : `TachianimeAppDelegate` est branché dans la coquille via `@UIApplicationDelegateAdaptor(TachianimeAppDelegate.self)` dans `Tachianime/TachianimeApp.swift` ; il enregistre les gestionnaires de fin d'événements de session pour que le système les transmette au réveil.
- **Vérification** : le dépôt est compilé par le workflow GitHub Actions (`macos-latest`, SDK iPhoneOS, Release, sans signature). Les tests sur appareil restent nécessaires pour valider le rendu MPV, le PiP, AirPlay, les défis WebView et les flux OAuth réels.

## 12. Reproductibilité

- `project.yml` (XcodeGen) décrit la cible, l'Info.plist généré, les réglages, le bridging header C ↔ Swift (`SWIFT_OBJC_BRIDGING_HEADER`) et un schéma partagé `Tachianime` utilisé par `xcodebuild`.
- `TachianimeKit/Package.swift` épingle les dépendances SPM (GRDB 7, Nuke 13, SwiftSoup 2.8+, ZIPFoundation 0.9.19+, MPVKit exactement 1.1.1) et déclare la cible C11 `CDalvikVM` (en-tête public `include/CDalvikVM.h`), dépendance de `TachianimeKit`.
- Aucun `.xcodeproj` n'est versionné : il est régénéré à chaque build. `Tachianime/Info.plist` est généré par XcodeGen.
- `tools/validate_repo.py` vérifie l'identité du projet (fichiers Swift, C, docs et workflow), la validité des JSON et des scripts JS, l'absence de marqueurs inachevés, les doublons de déclarations de types, l'équilibre des délimiteurs Swift, la présence des sources C/Dalvik et les jetons du projet, du paquet et du workflow.
- Le workflow GitHub Actions exécute l'auto-test C11 (`tools/dalvik_selftest`, fixture DEX générée par `make_fixture.py`) avant la compilation Xcode.
