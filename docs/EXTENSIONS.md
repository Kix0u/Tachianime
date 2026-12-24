# Guide des extensions APK/DEX de Tachianime

Ce document décrit le format des dépôts d'extensions, l'installation, le moteur JVM bjvm embarqué (C11 + Swift), les shims natifs iOS, la gestion des défis navigateur, les filtres et les préférences dynamiques.

## 1. Principe

Tachianime exécute **directement les archives APK** publiées dans les dépôts `index.min.json`, sans serveur intermédiaire et sans moteur JavaScript :

```
URL de dépôt → index.min.json (cache SQLite + repli hors ligne)
  → téléchargement APK → extraction ZIP des classes.dex / classesN.dex, i18n et icône
  → analyse DEX → traduction DEX→.class (cache JAR par extension) → VM JVM bjvm → stubs natifs → shims iOS
  → sources, filtres, préférences → épisodes et flux vidéo → lecteur (KSPlayer / AVPlayer)
```

- **Démarrage vierge** : aucun dépôt ni extension n'est pré-enregistré dans l'application. L'utilisateur ajoute ses propres URLs de dépôts dans **Explorer → Extensions → Dépôts**.
- **100 % local** : le bytecode Dalvik (`.dex`) est traduit sur l'appareil en classes JVM standard par `TachianimeKit/Sources/CDalvikVM` (C11), puis exécuté par la VM **bjvm** en C pur (`Vendor/bjvm`, interpréteur sans JIT) avec les JAR officiels `jdk23.jar`, `kotlin-stdlib` et `kotlinx`. Les API Android/Java/Kotlin utilisées par les extensions sont fournies par des shims natifs Swift (`Core/ExtensionShims`).
- **Aucun moteur JavaScript secondaire** : ni JavaScriptCore, ni interpréteur de scripts n'est embarqué.

---

## 2. Format du dépôt `index.min.json`

Un dépôt est un fichier `index.min.json` accessible en HTTP(S). Le format conseillé est un **tableau JSON** dont chaque entrée décrit un paquet d'extension et ses sources :

```json
[
  {
    "name": "Ma source",
    "pkg": "org.example.extension.fr",
    "apk": "apk/org.example.extension.fr-1.2.3.apk",
    "lang": "fr",
    "code": 123,
    "version": "1.2.3",
    "nsfw": false,
    "icon": "https://exemple.org/icon.png",
    "summary": "Catalogue d'animés en VOSTFR.",
    "sha256": "facultatif : empreinte SHA-256 de l'APK",
    "sources": [
      {
        "id": "1234567890",
        "name": "Ma source",
        "lang": "fr",
        "baseUrl": "https://exemple.org"
      }
    ]
  }
]
```

| Champ | Rôle |
| --- | --- |
| `pkg` | Identifiant de paquet de l'extension ; sert d'identifiant installé (`id`) et de clé de préférences. |
| `apk` | URL de l'archive APK, absolue ou relative à l'URL de l'index (`apk/...`). Les alias `apkUrl` et `id` (au lieu de `pkg`) sont acceptés. |
| `version` / `code` | Version lisible et code de version numérique de l'extension. |
| `lang` | Code de langue de l'extension (`fr`, `en`, `all`…). |
| `nsfw` | Masque l'extension et ses résultats quand « Masquer le contenu NSFW » est actif. |
| `name` | Nom affiché (à défaut, le nom de la première source ou du paquet est utilisé). |
| `icon` / `summary` | Icône et description facultatives. |
| `sources[]` | Liste des sources fournies par le paquet : `id`, `name`, `lang`, `baseUrl` (facultatif). Un même APK peut en déclarer plusieurs. |

Un index au format **objet** est également accepté : `{ "name": String, "version": Int, "extensions": [ { "pkg" ou "id", "apk", "version", "code", "lang", "nsfw", "icon", "summary", "sources[]" } ] }`.

- Le contenu brut de l'index est mis en cache dans la table `repositoryIndex` ; si le réseau échoue au prochain rafraîchissement, le cache est réutilisé (mode hors ligne).
- Les URL relatives (APK) sont résolues par rapport à l'URL de l'index (`ExtensionRepositoryService.resolveAPKURL`).
- Un dépôt est ajouté avec `ExtensionManager.addRepository(urlString:)`, rafraîchi avec `refreshRepository(url:)` ou `refreshAllRepositories()`, supprimé avec `removeRepository(url:)` (les extensions déjà installées sont conservées).

---

## 3. Installation, mise à jour et désinstallation

1. Ajouter l'URL de l'index dans **Explorer → Extensions → Dépôts** (feuille `ExtensionReposView`).
2. Installer une extension depuis l'onglet Extensions : l'archive APK est téléchargée (taille contrôlée), son empreinte SHA-256 est vérifiée si l'index en fournit une, puis tous ses fichiers `classes*.dex` sont extraits, fusionnés dans un JAR vérifié et exécutés dans une session JVM temporaire (`JvmExtensionRuntime`) ; la source est découverte et ses métadonnées lues.
3. L'APK est enregistré sous `Application Support/Tachianime/Extensions/<id>/<version>.apk` ; le record SQLite complet est créé (paquet, version, code de version, langue, NSFW, icône, traduction, sources, chemin de l'APK, dépôt d'origine).
4. En cas d'échec (APK illisible, aucun DEX, aucune source instanciable, empreinte incorrecte), aucun fichier ni record n'est conservé.
5. La section « Mises à jour disponibles » liste les versions plus récentes des dépôts (`availableUpdates`) ; « Tout mettre à jour » (`updateAllExtensions()`) les installe à la suite. La mise à jour remplace l'APK et invalide la session en conservant les préférences.
6. La désinstallation (`uninstall(id:)`) supprime le record, ses préférences et le dossier de l'extension. Elle est confirmée par une boîte de dialogue.

Les sauvegardes `.zip` incluent les APK (`extensions/apk/<id>.apk`) ; une sauvegarde `.json` ne contient que les métadonnées et l'extension APK est ignorée à la restauration si l'archive n'est pas présente.

---

## 4. Architecture du moteur JVM bjvm (C11 + Swift)

Le moteur vit dans `TachianimeKit/Sources/CDalvikVM` (C11) et `TachianimeKit/Sources/TachianimeKit/Core/DalvikVM` (Swift) :

| Étape | Fichier | Rôle |
| --- | --- | --- |
| Extraction APK | `Core/DalvikVM/ApkExtractor.swift` | Lecture ZIP de l'APK (ZIPFoundation) : `classes.dex` et `classesN.dex` (multi-dex), traductions `assets/i18n/*.properties`, icône, nom de paquet, version, libellé. Limites de taille et de nombre de fichiers. |
| Analyse DEX | `CDalvikVM/DexParser.h`, `CDalvikVM/DexParser.c` | En-tête `dex\n035`–`039`, contrôle d'intégrité, tables strings (MUTF-8) / types / protos / fields / methods / class_defs, `encoded_array` (valeurs statiques), `code_item` (registres, instructions, `tries`, `handlers`), décodage ULEB128 / SLEB128 / ULEB128p1, **contrôle strict des bornes** sur chaque lecture. |
| Traduction DEX → JVM | `CDalvikVM/DexToClass.c`, `CDalvikVM/NativeStubs.c` | Traduction complète des classes DEX en classfiles standard (champs, méthodes, constructeurs, `<clinit>`, tables de saut, gestionnaires d'exceptions, constant pool), écriture d'un JAR en cache dans le dossier de l'extension une seule fois à l'installation, et génération de stubs pour les classes externes (méthodes `native` routées vers les shims, interfaces abstraites, champs statiques via `<clinit>`/`<sget>`). |
| Backend JVM | `CDalvikVM/JvmBackend.c`, `Vendor/bjvm/` | Implémentation de l'API `dv_*` au-dessus de bjvm : résolution des méthodes (hiérarchie DEX, ponts covariants, interfaces, natifs), heap/tableaux/chaînes, champs réels et dynamiques, exceptions, enregistrement des méthodes natives avant chargement des classes, exécution des classfiles traduits sur une VM JVM C pure interpréteur (sans JIT ni pages WX). |
| Runtime & cache | `Core/DalvikVM/DexToClassConverter.swift`, `Resources/JvmRuntime/` | Localise le runtime embarqué (`jdk23.jar`, JAR Kotlin/Kotlinx officiels téléchargés par `scripts/fetch_jvm_runtime.sh` depuis le bundle `Bundle.main/JvmRuntime`), calcule l'empreinte de tous les DEX, fusionne `classes*.dex` en un seul `classes-translated.jar` dans `Application Support/Tachianime/Extensions/<id>/`, vérifie que toutes les classes déclarées, la classe principale (`ExtensionGenerated` / `SourceFactory`) et ses superclasses sont présentes, écrit la liste `classes-translated.classes.txt` et fournit le JAR au VM via `dv_vm_set_cached_jar`. |
| Pont Swift | `Core/DalvikVM/DalvikVM.swift`, `DalvikTypes.swift` | Wrapper `DalvikVM`, `DVValue`, registre de shims `DalvikShimRegistry` (handlers exacts, préfixes, solutions de repli), conversions C ↔ Swift, `DalvikShimHost` (`preferences`, `i18n`, `iconData`, `extensionId`). |
| Runtime | `Core/Extensions/JvmExtensionRuntime.swift`, `Core/DalvikVM/DalvikSession.swift` | Facade unique `JvmExtensionRuntime` : sessions bjvm paresseuses par extension (file série dédiée), découverte des sources, index des classes et méthodes, invocation des hooks, SDK de source, conversion des réponses en DTO. Aucun chemin d'exécution hérité n'est conservé. |
| Stockage | `Core/DalvikVM/DalvikExtensionStorage.swift` | Chemins des APK, lecture/écriture/suppression atomiques. |
| Hôte de source | `Core/DalvikVM/ExtensionSourceShims.swift` | Shims des classes de source : modèles, filtres, requêtes HTTP par défaut, extraction HTML, `setupPreferenceScreen`. |

Caractéristiques principales :

- **Valeurs et pont** : les valeurs manipulées par le pont Swift sont des `dv_value` (entier, flottant, double, référence d'objet ou nul) ; les classes DEX traduites s'exécutent sur bjvm et les appels natifs traversent le shim C vers le registre Swift (`DalvikShimRegistry`).
- **Classes et dispatch** : la résolution (`resolve_method` dans `JvmBackend.c`) parcourt la classe et ses superclasses, tient compte des méthodes pont (covariance des types de retour), des interfaces implémentées et ne consulte les shims natifs qu'en dernier recours ; les méthodes `abstract`/`native` sans shim déclenchent une erreur explicite. `dv_vm_resolve_signature` expose cette résolution au pont Swift (`DalvikVM.resolveMethodSignature`) : `DVLInvoke.callMethod` choisit la signature réelle avant un appel unique et propage l'erreur d'origine au lieu de la masquer par une dernière tentative. Les lambdas et références de méthode (`Object->invoke`) sont résolues vers `kotlin.jvm.functions.FunctionN` et les objets fonction du DEX.
- **Assignabilité des types natifs** : `check-cast` et `instance-of` reconnaissent les hiérarchies des types émulés (OkHttp `Response` → `Closeable`, Okio, Jsoup, collections Java/Kotlin, Android, JSON) via une table d'assignabilité native (`dv_native_assignable`) en complément des classes du DEX.
- **Constructeurs et champs statiques** : `<clinit>` est exécuté au premier accès ; les champs statiques hors DEX passent par des handlers natifs (`<sget>`/`<sput>` conventionnels).
- **Exceptions** : `throw`, conversions et erreurs d'exécution sont représentés comme exceptions Dalvik ; les blocs `try`/`catch` du bytecode sont pris en charge et une exception non interceptée devient une `ExtensionError.dalvik` lisible.
- **SDK de source exposé** : `getPopularAnime(page)`, `getLatestUpdates(page)`, `getSearchAnime(page, query, filters)`, `getAnimeDetails(anime)`, `getEpisodeList(anime)`, `getVideoList(episode)`, `getUrlWithoutDomain`, `getVersionId`, `supportsLatest`, `SourceFactory.createSources()` et calcul déterministe de l'identifiant de source (`generatedSourceId(name:lang:versionId:)` : MD5 tronqué, bit de signe neutralisé).
- **Multi-dex et i18n** : tous les DEX de l'APK sont chargés ; les traductions `assets/i18n/*.properties` sont exposées aux shims `lib-i18n` et `ResourceBundle`.
- **Pas de ramasse-miettes** : les objets alloués restent valides jusqu'à la destruction de la VM ; la profondeur d'appel est bornée (128 niveaux).
- **API C stable** : `include/CDalvikVM.h` expose le chargement d'un DEX (`dv_dex_load`), la création/destruction de VM (`dv_vm_create`, `dv_vm_destroy`), l'ajout de DEX (`dv_vm_add_dex`), l'enregistrement de handlers natifs, l'instanciation, l'invocation de méthodes et l'accès aux valeurs.

### Auto-tests C11

`tools/dalvik_selftest` contient une fixture DEX (Python) et deux programmes :

- `selftest.c` vérifie l'exécution d'opcodes (arithmétique, comparaisons flottantes, récursion, callback natif, tableaux, `try`/`catch`, chaînes, champs, instanciation, `check-cast`, méthode inconnue) ;
- `parser_selftest.c` vérifie le parseur binaire : en-tête, tables, `encoded_array`, `code_item`, ULEB128/SLEB128 et rejet des buffers tronqués.

Les commandes de compilation et d'exécution sont dans [BUILD.md](BUILD.md) (§3.5). Le workflow GitHub Actions les exécute avant la compilation Xcode.

---

## 5. Shims natifs iOS

Les shims sont enregistrés par `installPlatformShims(registry:host:)` (qui appelle aussi les installateurs des modules auxiliaires), `installLanguageShims` et `installSourceShims` avant le chargement des DEX.

| Paquet / classe | Fichier(s) | Implémentation |
| --- | --- | --- |
| `okhttp3.*` | `PlatformOkHttpShims.swift` | `OkHttpClient`/`Builder` (délais, redirections, `cookieJar`, intercepteurs), `Request`/`Request.Builder`, `Response`/`Response.Builder`, `ResponseBody` (`string`, `bytes`, `byteStream`, `charStream`, `source`), `Headers`/`Headers.Builder`, `FormBody`/`Builder`, `MultipartBody`/`Builder`/`Part`, `HttpUrl`/`Builder`, `MediaType`, `RequestBody`, `Call` (`execute`/`enqueue`), `Interceptor.Chain`, `Cookie`/`Cookie.Builder`/`CookieJar`. Les requêtes passent par `URLSession` via `DalvikPlatformSupport` ; les cookies sont fusionnés depuis `HTTPCookieStorage.shared` et `PlatformCookieStore`, et les `Set-Cookie` reçus sont recopiés dans les deux stockages. User-Agent par défaut : `DalvikPlatformSupport.defaultUserAgent`. |
| `okio.*` | `PlatformOkioShims.swift` | `ByteString` (`encodeUtf8`, `decodeBase64`/`Hex`, `utf8`, `toByteArray`, `hex`, `base64`, hachages), `Buffer` (`write`, `readUtf8`, `readByteString`, `readByteArray`, `readUtf8Line`, `size`, `skip`…), utilisés par `ResponseBody.source()`/`byteStream()`. |
| `org.jsoup.*` | `LangJsoupShims.swift` | `Jsoup.parse`, `Document`, `Element`, `Elements`, `TextNode`, `Comment`, `DataNode`, `Attributes` adossés à SwiftSoup (Kanna pour XPath) : sélecteurs CSS, `select`, `selectFirst`, `getElementById`, `getElementsByClass/Tag/Attribute`, `attr` (dont `abs:href` / `abs:src`), `text`, `ownText`, `wholeText`, `html`, `outerHtml`, `data`, `parent`, `children`, `firstElementChild`, `nextElementSibling`, `previousElementSibling`, `append`/`prepend`/`before`/`after`/`remove`, etc. |
| `android.webkit.*`, `android.content.Context` | `PlatformWebViewShims.swift`, `PlatformWebSupport.swift`, `WebViewBridgeController.swift`, `Core/Extensions/HeadlessWebView.swift` | `WebView` (`loadUrl`, `postUrl`, `loadDataWithBaseURL`, `evaluateJavascript`, `reload`, `getUrl`, `getTitle`, `getSettings`, `setWebViewClient`, `setWebChromeClient`), `WebViewClient`, `WebChromeClient`, `CookieManager` (`getCookie` fusionné, `setCookie` miroir, `removeAllCookies`), `ValueCallback`, `Looper`/`Handler`/`Message`, `Context`. Résolution silencieuse puis feuille interactive (voir §6). |
| `androidx.preference.*`, `android.content.SharedPreferences` | `PlatformPreferenceShims.swift`, `PlatformAndroidShims.swift`, `ExtensionPreferencesBridge.swift` | `PreferenceScreen`, `PreferenceCategory`, `PreferenceGroup`, `Preference`, `PreferenceManager`, `ListPreference`, `MultiSelectListPreference`, `EditTextPreference`, `SwitchPreference`/`SwitchPreferenceCompat`, `CheckBoxPreference`, `TwoStatePreference`, `DialogPreference`, `SharedPreferences` et son éditeur. Persistance via `DalvikPreferenceStore` ; modèle exposé à SwiftUI (`ExtensionPreferenceField`, sections, tri par `order`). |
| `javax.crypto.*`, `java.security.*`, `java.util.Base64`, `android.util.Base64` | `PlatformCryptoShims.swift` | `MessageDigest` (MD5, SHA-1/256/384/512), `Cipher` (AES/CBC, ECB, CTR, GCM ; RC4), `SecretKeySpec`, `IvParameterSpec`, `GCMParameterSpec`, `Mac` (HmacMD5/SHA-1/256/384/512), `KeyGenerator`, `PBEKeySpec` + `SecretKeyFactory` (PBKDF2), `SecureRandom`, `Base64` (standard, URL-safe, sans padding). Adossés à CryptoSwift et CryptoKit. |
| `lib-i18n`, ressources | `PlatformExtensionSupportShims.swift`, `Core/DalvikVM/ApkExtractor.swift` | `ClassLoader.getResourceAsStream`, `InputStreamReader`/`Reader`, `PropertyResourceBundle`/`ResourceBundle`, `Properties`, `Calendar`/`GregorianCalendar` ; traductions lues depuis `assets/i18n/*.properties` et exposées par `DalvikShimHost.i18n` (repli langue de base, `default`, `en`). Les classes `lib-i18n` du DEX s'exécutent sur ces API. |
| `lib-dataimage` | `PlatformDataImageShims.swift` | Décodage des images `data:image/...;base64,...` (et URL loopback équivalentes) dans le client HTTP, avec réponse synthétique `image/*` et types de contenu associés. |
| `org.json.*`, `com.google.gson.*`, `kotlinx.serialization.json.*` | `PlatformSerializationShims.swift` | `JSONObject`/`JSONArray`, `JsonObject`/`JsonArray`/`JsonPrimitive`/`JsonNull`/`Gson` (mapping des objets JSON vers les classes DTO du DEX), `Json`/`JsonElement`, primitives JSON. |
| `rx.Observable`, `rx.Single`, `kotlinx.coroutines.*` | `PlatformCoroutineShims.swift` | `Observable`/`Single`/`Completable` (`fromCallable`, `just`, `create`, `map`, `filter`, `flatMap`, `subscribe`, `blocking*`, `await*`), `Dispatchers`, `GlobalScope`, `runBlocking`, `launch`, `async`/`await`, `withContext`, `delay`, `Job`/`Deferred`/`Mutex` — exécution synchrone sur la file de la session. |
| `android.net.*`, `android.util.*`, `android.os.*`, `android.content.*`, `java.net.*`, `java.io.*` | `PlatformAndroidShims.swift`, `LangMiscJavaShims.swift` | `Uri`, `Log`, `Toast`, `Base64`, `Html`, `TextUtils`, `Pair`, `Intent` minimal, `URL`/encodage, flux d'octets en mémoire, `Pattern`, `SimpleDateFormat`/`DateFormat`/`Calendar`/`TimeZone`, `URLEncoder`/`URLDecoder`. |
| `java.lang.*`, `java.util.*`, `java.text.*`, `java.math.*` | `LangCoreShims.swift`, `LangMiscJavaShims.swift`, `LangCollectionShims.swift` | Chaînes, nombres, `StringBuilder`, `Math`, `System`, `ClassLoader`, dates, collections (`ArrayList`, `HashMap`, `HashSet`, `LinkedHashMap`, listes/ensembles immuables, `Arrays`, `Collections`, `Objects`, `Set<String>`), `BigInteger`/`BigDecimal`, `String.format`. |
| `kotlin.*`, `kotlin.collections.*`, `kotlin.text.*`, `kotlin.ranges.*`, `kotlin.jvm.*` | `LangKotlinShims.swift`, `LangKotlinExtraShims.swift`, `LangCollectionShims.swift`, `KotlinStdlibShims.swift` | `Unit`, `Pair`, `Triple`, `Result`/`ResultKt`, séquences, `IntRange`/`LongRange`, `Regex`, fonctions d'extension `String`/`Collection`/`List` (`isNullOrBlank`, `trim`, `split`, `toIntOrNull`, `filter`, `map`, `firstOrNull`, `joinToString`, `plus`, `getOrElse`…), `IntrinsicsKt`, `Lazy` (`lazy` 1 et 2 arguments, `InitializedLazyImpl`), `Function0`…`Function22`, `FunctionN`, lambdas et références de méthode (`Lambda`, `invoke`), `ArrayDeque`, `ComparisonsKt`/`RangesKt` (coercitions), `EnumEntriesKt`, `MathKt`, `DurationKt`, `CloseableKt`, `FilesKt`, coroutines de base (`runBlocking`, `launch`, `async`/`await`, `withContext`, `delay`, `Mutex`, `Dispatchers`, `GlobalScope`). |
| Ponts d'extension complémentaires | `PlatformExtraShims.swift`, `PlatformInjektShims.swift`, `PlatformNetworkShims.swift` | Modèles et compléments des classes de source étendues (`Hoster`, `FetchType`, `AnimeFilterList`, `Video` complet, `SAnimeEpisodeUpdate`, `AnimeRelation`, `StringTokenizer`, `Base64`, `MessageDigest`…), injection de dépendances (`Injekt`, `addSingleton`, `addFactory`, `get`, `createInstance`), types réseau et texte (`Headers`, `HttpUrl`, `MediaType`, `Cookie`, `FormBody`, `MultipartBody`, `ResponseBody` bout en bout, `XML`, `Html`, `Uri`, `URLUtil`, `Pattern`…). Enregistrés via `installPlatformShims` (`installNetworkExtensionShims`, `installInjektShims`, `installPlatformExtraShims`). |
| Classes de source | `ExtensionSourceShims.swift` | `AnimeSource`, `AnimeHttpSource`, `ParsedAnimeHttpSource`, `ConfigurableAnimeSource`, `AnimeSourceFactory`, modèles de filtres, `AnimeFilterList`, `AnimesPage`, requêtes par défaut et hooks de recherche. |

Les URL et en-têtes (Référent, User-Agent, cookies) issus des requêtes d'extension sont conservés dans les `VideoSource` renvoyés à l'interface et transmis au lecteur KSPlayer/AVPlayer.

---

## 6. WebView, défis Cloudflare et cookies

Le shim `android.webkit.WebView` reproduit le comportement de l'application de référence :

1. **Résolution silencieuse** : `PlatformWebSupport.solve(urlString:userAgent:timeout:)` charge la page dans un `WKWebView` headless sur le `@MainActor`, avec le même User-Agent que le client réseau (celui de la requête ou `DalvikPlatformSupport.defaultUserAgent`). Il attend que le défi (Cloudflare, interstitiel, CAPTCHA) se résolve tout seul.
2. **Bascule automatique** : si un défi persiste au-delà de la fenêtre de grâce (8 s) ou si le délai expire avec un challenge actif (Cloudflare « Just a moment », `cf-chl`, challenge-platform, hCaptcha, reCAPTCHA, Turnstile, « Verify you are human », Ray ID), le solveur ouvre la **feuille modale interactive** via `WebViewBridgeController.shared.presentAndWait(...)`.
3. **Feuille interactive** (`ExtensionWebViewSheet`, attachée à la racine par `.presentsExtensionWebView()`) : barre d'adresse éditable avec bouton « Aller », bouton rafraîchir, bouton « Terminé », indicateur de progression, bandeau de défi ou d'erreur, WKWebView interactif. L'utilisateur valide le CAPTCHA puis touche « Terminé ».
4. **Synchronisation** : après chaque résolution (silencieuse ou interactive), les cookies (`cf_clearance` inclus) sont copiés dans `HTTPCookieStorage.shared` et `PlatformCookieStore.shared`, avec le User-Agent associé.
5. **Client réseau** : `okhttp3` relit ces cookies avant chaque requête et transmet le User-Agent ; `CookieManager.getCookie(url)` fusionne les deux stockages. Une résolution WebView débloque donc immédiatement les requêtes de l'extension.
6. **Accès manuel** : le bouton WebView de `BrowseSourceScreen` et de `ExtensionDetailsScreen` appelle `WebViewBridgeController.shared.present(url:userAgent:headers:)` pour ouvrir la feuille directement.
7. **Effacement** : « Effacer les cookies » dans les détails d'une extension (`ExtensionManager.clearCookies()`) vide `PlatformCookieStore`, `HTTPCookieStorage` et le cache URL.

Les appels Dalvik vers `WebView.loadUrl`, `loadDataWithBaseURL`, `evaluateJavascript` ou `CookieManager` attendent le résultat sans jamais bloquer le thread principal (la VM s'exécute sur la file série de l'extension, la WebView sur le `@MainActor`).

---

## 7. Filtres dynamiques (`FilterList`)

`getFilterList()` renvoie une liste ordonnée de filtres. `DalvikSession.collectFilters` les convertit en `[FilterDefinition]` (identifiants `f0`, `f1`… dans l'ordre déclaré ; un groupe consomme un identifiant, ses enfants suivent). La feuille `SourceFilterSheet` (et son alias `S6FilterSheet`) affiche tous les types et transmet les valeurs au moteur dans un dictionnaire `[String: String]` :

| Type de filtre | Rendu dans la feuille | Valeur transmise (`fN`) |
| --- | --- | --- |
| `Filter.Header` | Titre de section | aucune |
| `Filter.Separator` | Séparateur | aucune |
| `Filter.Group` | Bloc repliable ; les filtres enfants suivent | aucune |
| `Filter.Select` | Menu des options | index décimal de l'option dans `values` |
| `Filter.Text` | Champ de texte | texte brut |
| `Filter.CheckBox` | Interrupteur | `"true"` ou `"false"` |
| `Filter.TriState` | 3 états : Inclure / Exclure / Ignorer | `"include"` ou `"exclude"` (vide si ignoré) |
| `Filter.Sort` | Menu des options + sens croissant / décroissant | `"<index>:<asc\|desc>"` |
| `Filter.MultiSelect` | Liste de cases à cocher | indices décimaux séparés par des virgules (`"0,2"`) ; vide si aucun |

La feuille propose aussi « Réinitialiser », les chips de filtres actifs (retirables), « Enregistrer la recherche » (nom unique ; doublon refusé) et la liste des recherches sauvegardées de la source (appliquer ou supprimer). Les recherches enregistrées alimentent le catalogue (`BrowseSourceScreen`) et le flux agrégé (`FeedScreen`).

---

## 8. Préférences dynamiques

`setupPreferenceScreen(screen)` remplit un écran de préférences natif ; le moteur en extrait une liste de champs `ExtensionPreferenceField` rendus par le formulaire SwiftUI `ExtensionPreferencesView` :

| Type de champ | Origine dans l'extension | Rendu SwiftUI |
| --- | --- | --- |
| `info` | `Preference` simple | Ligne d'information (titre, résumé) |
| `toggle` | `SwitchPreferenceCompat`, `CheckBoxPreference`, `TwoStatePreference` | Interrupteur ; valeur JSON booléenne |
| `list` | `ListPreference` (entries / entryValues) | Menu d'options ; valeur texte |
| `multiSelect` | `MultiSelectListPreference` | Cases à cocher ; valeur JSON tableau de chaînes |
| `text` | `EditTextPreference` | Champ texte, validé à la perte de focus ou sur « Terminé » |
| `secureText` | `EditTextPreference` avec `inputType` mot de passe | Champ sécurisé |

- Les `PreferenceCategory` et `PreferenceScreen` renseignent `section` (titre de section) ; les champs sont triés par `order` de façon stable. Les résumés `%s` sont résolus avec la valeur courante.
- Les valeurs sont stockées dans un `UserDefaults` isolé par paquet (`suiteName` : `app.tachianime.extension.<pkgName>`, clé JSON `values`), avec un miroir dans la table `extensionPreference` et une amorce depuis les valeurs par défaut. Les shims `SharedPreferences`, `ListPreference`, `SwitchPreferenceCompat`, etc. écrivent immédiatement dans ce stockage, ce qui rend `getValue()`, `isChecked()`, `getValues()` et les résumés cohérents pendant la session.
- `ExtensionManager.preferenceFields(for:)`, `storedPreferences(for:)` et `setPreference(extensionId:key:value:)` exposent ces valeurs à l'interface ; une valeur `nil` supprime la clé.
- Les options propres à Tachianime (sources désactivées, incognito d'extension) sont stockées par `BrowsePreferences` (`UserDefaults.standard`, préfixe `tachianime.browse.*`).

---

## 9. Contrat d'une extension APK

Une extension APK est une application Kotlin/Java compilée en bytecode Dalvik, sans interface graphique. Le moteur :

1. charge tous les DEX de l'APK et exécute les initialiseurs statiques (`<clinit>`) à la demande ;
2. recherche une fabrique de sources (`AnimeSourceFactory` exposant `createSources`) ou, à défaut, une classe concrète dérivant de `AnimeSource` ;
3. instancie chaque source et lit ses propriétés (`name`, `lang`, `baseUrl`, `supportsLatest` ou hooks associés) ;
4. appelle les hooks suivants, selon ce que la classe implémente :

| Hook | Arguments | Rôle |
| --- | --- | --- |
| `getPopularAnime(page)` | page entière | Page de populaires (repli : `popularAnimeRequest` + `popularAnimeParse`). |
| `getLatestUpdates(page)` | page entière | Derniers ajouts (repli : `latestUpdatesRequest` / `latestAnimeRequest` + `latestUpdatesParse` / `latestAnimeParse`). |
| `getSearchAnime(page, query, filters)` | page, requête, `AnimeFilterList` | Recherche avec filtres (repli : `searchAnimeRequest` + `searchAnimeParse`). |
| `getAnimeDetails(anime)` | animé | Fiche complète. |
| `getEpisodeList(anime)` | animé | Épisodes. |
| `getVideoList(episode)` | épisode | Sources vidéo et sous-titres. |
| `getFilterList()` | aucun | Définitions de filtres dynamiques. |
| `setupPreferenceScreen(screen)` | `PreferenceScreen` | Écran de préférences natif. |

Les classes de base fournissent les squelettes usuels : `request`/`parse` de listes, `animeDetailsRequest`/`animeDetailsParse`, `episodeListRequest`/`episodeListParse`, `videoListRequest`/`videoListParse`. Les objets renvoyés (pages, animés, épisodes, vidéos) sont convertis en `AnimeDTO`, `EpisodeDTO` et `VideoSource` ; les champs facultatifs (couverture, genres, statut, auteur, description, sous-titres, headers, qualité) sont lus de façon tolérante.

Une même extension peut déclarer plusieurs sources (`sources[]` dans l'index ou `createSources()` dans le DEX) : chacune possède son nom, sa langue et sa `baseUrl`, et apparaît comme une entrée distincte dans l'onglet Sources.

---

## 10. Sécurité et bonnes pratiques

- **SHA-256** : fournissez une empreinte dans l'index pour garantir l'intégrité de l'APK ; l'installation échoue si elle ne correspond pas.
- **HTTPS** : privilégiez les dépôts en HTTPS. Les URL HTTP sont acceptées pour certaines sources mais exposent le contenu aux interceptions.
- **Erreurs** : lancez des exceptions avec un message clair plutôt que de renvoyer des données vides silencieuses ; l'interface affiche le message à l'utilisateur.
- **Performance** : paginez par 20 à 30 éléments, évitez les allocations massives en boucle (pas de ramasse-miettes) et limitez les appels WebView aux pages réellement protégées.
- **Limites réseau** : requêtes HTTP 5 à 120 s (30 s par défaut), WebView 5 à 120 s (45 s par défaut), réponses HTTP chargées en mémoire. Ne téléchargez pas les vidéos via le client HTTP de l'extension : renvoyez leurs URL au lecteur.
- **Confiance** : n'installez que des dépôts de confiance. Les shims n'exposent ni le système de fichiers arbitraire ni les jetons des trackers.

---

## 11. Limites connues du moteur JVM bjvm

- **Coroutines réellement suspendues** : une méthode qui renvoie `COROUTINE_SUSPENDED` (suspension haut niveau) produit une erreur explicite ; les chaînes d'appels synchrones, `runBlocking`, `launch`/`async` et les callbacks Kotlin usuels fonctionnent.
- **Sérialisation typée** : les arbres JSON `kotlinx.serialization` (`JsonObject`, `JsonArray`, `JsonElement`) et Gson (mapping vers les DTO du DEX) sont pris en charge ; le décodage générique `decodeFromString` vers une classe générée n'est pas émulé.
- **Entrées-sorties** : `ResponseBody.byteStream()`, `source()` et `charStream()` sont disponibles via `okio.Buffer` ; `java.net.URL.openConnection()` et `openStream()` ne sont pas disponibles (utilisez `OkHttpClient`).
- **Réflexion** : les classes de source et les modèles émulés sont accessibles ; la réflexion arbitraire sur des classes Java absentes n'est pas disponible.
- **Pas de ramasse-miettes** et profondeur d'appel limitée à 128 niveaux : les extensions doivent éviter les allocations massives en boucle.
- **Manifeste** : le paquet et la version proviennent de l'index du dépôt (et des propriétés de l'APK extraites par `ApkExtractor`) ; le manifeste binaire Android n'est pas analysé et les sources sont découvertes directement dans les DEX.
- **Couverture des shims** : les classes Android/Java hors du périmètre listé au §5 (services, UI Android, NDK, bibliothèques natives `.so`) ne sont pas émulées ; les tests sur appareil avec des dépôts réels restent nécessaires.
- **Placeholders hérités** : certaines extensions modernes conservent une méthode `popularAnimeRequest(Int)` qui lève `UnsupportedOperationException` ; la requête populaire réelle passe par la méthode suspendue `getPopularAnime(Int, Continuation)`.

---

## 12. Dépannage

| Symptôme | Cause probable et piste |
| --- | --- |
| « APK invalide » ou « aucun fichier DEX » | L'URL `apk` de l'index ne pointe pas sur une archive ZIP valide ou l'archive ne contient pas de `classes.dex`. |
| « Aucune source instanciable » | La fabrique de sources n'expose pas `createSources` et aucune classe concrète ne dérive de la classe de base des sources ; vérifier l'obfuscation éventuelle du paquet. |
| Erreur « méthode native non prise en charge » | Le bytecode appelle une classe ou une méthode Java/Android non émulée ; le message indique la classe et la méthode concernées. |
| Liste vide sans erreur | La source a renvoyé une page vide ou une exception a été interceptée par son propre `try`/`catch`. |
| Absence de filtres | La source n'implémente pas `getFilterList` ; les filtres restent indisponibles mais le catalogue fonctionne. |
| Défi navigateur (Cloudflare) | Le shim WebView charge d'abord la page dans une WKWebView invisible et attend la résolution ; si le défi persiste, la feuille interactive s'ouvre automatiquement. Après validation et « Terminé », les cookies (`cf_clearance`) et le User-Agent sont partagés avec `OkHttpClient`. Le bouton WebView des écrans Source et Détails permet aussi d'ouvrir la page manuellement. |
| « Moteur JVM : source suspendue » | La source utilise une coroutine réellement suspendue au niveau supérieur ; utiliser `runBlocking` ou des appels synchrones dans l'extension. |
| Échec de l'auto-test C11 | Relancer les commandes de [BUILD.md](BUILD.md) (§3.5) et vérifier que `python3` et `cc` sont disponibles. |

---

## 13. Test de fumée sur extensions réelles

`tools/apk_e2e` valide le moteur C11 sur de véritables archives APK, sans Xcode :

| Fichier | Rôle |
| --- | --- |
| `tools/apk_e2e/fetch_real_apks.py` | Télécharge l'index public d'un dépôt d'extensions, sélectionne deux extensions (langue française et indonésienne), télécharge leurs APK dans un cache local et extrait `classes*.dex`. |
| `tools/apk_e2e/real_apk_smoke.c` | Harnais C11 lié à `DexParser.c`, `DexToClass.c`, `NativeStubs.c`, `JvmBackend.c` et aux objets bjvm : charge les DEX, découvre la classe de source, l'instancie, lit `getName`/`getLang`/`getBaseUrl`, construit `getFilterList()` puis exécute la requête populaire. |
| `tools/apk_e2e/real_apk_e2e.py` | Orchestre le téléchargement, la compilation du harnais (`cc`), l'exécution et le rapport ; code de sortie non nul en cas d'échec. Options : `--work-dir`, `--dex-dir`, `--offline`, `--skip-fetch`, `--binary`, `--verbose`. |

Le harnais vérifie, pour chaque APK :

1. chargement de tous les DEX et découverte de la source (`SourceFactory` ou classe concrète dérivant de la source de base) ;
2. instanciation réelle (constructeur `<init>` du bytecode) et lecture des métadonnées ;
3. `getFilterList()` : liste de filtres construite dans le tas de la VM ;
4. requête populaire : si `popularAnimeRequest(Int)` est un placeholder qui lève `UnsupportedOperationException`, le harnais l'indique (`SKIP`) et exécute la méthode suspendue `getPopularAnime(Int, Continuation)` ; la page renvoyée doit être une instance de page de résultats.

Le workflow GitHub Actions exécute `python3 tools/apk_e2e/real_apk_e2e.py` après les auto-tests C11 ; les archives téléchargées restent dans un dossier temporaire et ne sont jamais versionnées. En local :

```bash
python3 tools/apk_e2e/real_apk_e2e.py
```

Le test nécessite un accès réseau à l'index public et un compilateur C11 (`cc`).
