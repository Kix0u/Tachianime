# Compilation et installation de Tachianime

Ce guide couvre la compilation locale sur macOS, la compilation automatique par GitHub Actions, la récupération de l'IPA non signé et son installation sur iPhone ou iPad avec SideStore ou AltStore.

## 1. Prérequis

| Outil | Version | Remarque |
| --- | --- | --- |
| macOS | 15 ou plus récent | Nécessaire pour Xcode 26 et le SDK iOS 26. |
| Xcode | 26 ou plus récent | Requis : le SDK iOS 26 fournit les API utilisées dans les blocs `#available(iOS 26.0, *)` (Liquid Glass), et les paquets résolus (GRDB 7.12, Nuke 13, Alamofire 5.10.2) demandent Swift 6.1 ou plus récent. Le déploiement reste iOS 17.0. |
| XcodeGen | dernière version | `brew install xcodegen`. |
| Accès réseau | — | Résolution des paquets Swift (GRDB, Nuke + NukeUI, SwiftSoup, Kanna, ZIPFoundation, SwiftProtobuf, Alamofire, CryptoSwift, UIImageColors, KeychainAccess, KSPlayer + FFmpegKit, LibTorrentSMP, OpenSSL-Package) et téléchargement des binaires KSPlayer/FFmpegKit, du xcframework `LibTorrent` (`ios-arm64`) et du xcframework `OpenSSL` (`ios-arm64`). |
| Compte Apple | facultatif en local | Un compte développeur gratuit suffit pour installer sur son propre appareil depuis Xcode. |

La cible de déploiement est **iOS 17.0**. Les familles d'appareils prises en charge sont iPhone et iPad.

## 2. Structure générée

- `project.yml` est la source de vérité XcodeGen : cible `Tachianime`, schéma partagé `Tachianime`, Info.plist généré dans `Tachianime/Info.plist`, dépendance du paquet local `TachianimeKit` et bridging header `Tachianime/Tachianime-Bridging-Header.h` (`SWIFT_OBJC_BRIDGING_HEADER`).
- `TachianimeKit/Package.swift` déclare les dépendances SPM, la cible C11 `CDalvikVM` (`Sources/CDalvikVM`, en-tête public `include/CDalvikVM.h`) et la cible `TachianimeKit` (code Swift : `Core/DalvikVM`, `Core/ExtensionShims`, `Features/Browse`…), qui dépend de `CDalvikVM`. Tous les fichiers `.swift` et `.c` de ces dossiers sont inclus automatiquement par SwiftPM.
- `Tachianime.xcodeproj`, `Tachianime/Info.plist` et `TachianimeKit/Package.resolved` sont générés : ils ne sont pas versionnés.

## 3. Compilation locale

### 3.1 Préparer le projet

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project Tachianime.xcodeproj -scheme Tachianime -resolvePackageDependencies
```

La résolution des paquets télécharge les sources de KSPlayer et de FFmpegKit ainsi que les xcframeworks `LibTorrent` (LibTorrentSMP) et `OpenSSL` (OpenSSL-Package 3.6.5000, tranche `ios-arm64`) : la première résolution peut prendre plusieurs minutes. `OpenSSL.framework` est requis au lancement par `LibTorrent.framework` (`@rpath/OpenSSL.framework/OpenSSL`) et doit être embarqué dans `Tachianime.app/Frameworks/` ; le workflow vérifie sa présence avant d'empaqueter l'IPA.

Pour ouvrir le projet dans Xcode :

```bash
open Tachianime.xcodeproj
```

Sélectionnez ensuite votre appareil et lancez l'application. Pour une installation sur un appareil réel depuis Xcode, choisissez votre équipe dans l'onglet *Signing & Capabilities* (ou ajoutez `DEVELOPMENT_TEAM` à votre convenance) ; le bundle est `app.tachianime.ios`.

### 3.2 Compiler sans signature (Release, iphoneos)

```bash
xcodebuild \
  -project Tachianime.xcodeproj \
  -scheme Tachianime \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build
```

Le produit se trouve dans `build/Build/Products/Release-iphoneos/Tachianime.app`.

### 3.3 Empaqueter l'IPA non signé

Un IPA est une archive ZIP contenant un dossier `Payload/` avec l'application :

```bash
rm -rf Payload Tachianime-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/Tachianime.app Payload/
zip -qry Tachianime-unsigned.ipa Payload
ls -lh Tachianime-unsigned.ipa
```

Vérifications utiles :

```bash
test -x build/Build/Products/Release-iphoneos/Tachianime.app/Tachianime
test -f build/Build/Products/Release-iphoneos/Tachianime.app/Frameworks/OpenSSL.framework/OpenSSL
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' build/Build/Products/Release-iphoneos/Tachianime.app/Info.plist
# → app.tachianime.ios
unzip -l Tachianime-unsigned.ipa | head
```

### 3.4 Vérifications statiques du dépôt

```bash
python3 tools/validate_repo.py
```

Le script contrôle l'identité du projet (aucune référence à d'autres applications ; une seule URL de référence technique est autorisée dans `docs/ARCHITECTURE.md`), la validité des JSON, l'absence de marqueurs `TODO` / `FIXME` / `not implemented`, les doublons de types Swift de premier niveau, l'équilibre des délimiteurs, la présence des fichiers requis (parseur DEX, traducteur `DexToClass`, stubs `NativeStubs`, backend `JvmBackend`, `Vendor/bjvm`, script de runtime, shims natifs, `Core/DalvikVM`, `Features/Browse`, auto-tests) et les jetons de `project.yml`, `Package.swift` et du workflow. La section « moteur natif pur » vérifie aussi qu'aucun dépôt `index.min.json`, script JavaScript ou moteur JavaScriptCore n'est embarqué dans le paquet, que tous les shims sont enregistrés dans `installPlatformShims` et que la feuille WebView interactive est attachée dans `TachianimeRootView`. Il renvoie un code de sortie non nul en cas d'écart.

### 3.5 Auto-tests du moteur d'extensions (runtime, bjvm, traduction, backend)

Sans Xcode ni simulateur, le moteur se compile et s'auto-teste avec un compilateur C (C11 + extensions C23 pour bjvm), Python 3 et les JAR runtime :

```bash
bash scripts/fetch_jvm_runtime.sh          # télécharge les JAR officiels dans Resources/JvmRuntime
bash tools/bjvm_selftest/build_and_run.sh  # compile Vendor/bjvm + pont et exécute Java/Kotlin réels
bash tools/dex_to_class_selftest/run_selftest.sh  # traduction DEX → .class/JAR + exécution sur bjvm
bash tools/jvm_backend_selftest/run_selftest.sh   # API dv_* complète sur bjvm + shims natifs

python3 tools/dalvik_selftest/make_fixture.py /tmp/tachianime-dex-fixture.dex
cc -std=c11 -O2 -Wall -Wextra -Werror \
  -I TachianimeKit/Sources/CDalvikVM/include \
  -I TachianimeKit/Sources/CDalvikVM \
  tools/dalvik_selftest/parser_selftest.c \
  TachianimeKit/Sources/CDalvikVM/DexParser.c \
  -lm -o /tmp/tachianime-dex-parser-selftest
/tmp/tachianime-dex-parser-selftest /tmp/tachianime-dex-fixture.dex
```

- `tools/bjvm_selftest/build_and_run.sh` compile l'interpréteur bjvm (sans JIT), le pont `tjvm_bridge.c` et le probe, puis exécute des classes Java et Kotlin réelles sur `jdk23.jar` et `kotlin-stdlib`.
- `tools/dex_to_class_selftest` vérifie la traduction `DexToClass` (structure des classfiles, ZIP/JAR, tables, exceptions, opcodes) puis exécute les classes traduites sur bjvm (`run_translated.c`).
- `tools/jvm_backend_selftest` exécute l'auto-test historique de l'API `CDalvikVM` (`tools/dalvik_selftest/selftest.c`) contre `JvmBackend` + `NativeStubs` + `DexToClass` + bjvm : arithmétique, récursion, tableaux, `try`/`catch`, champs, héritage, lambdas, interfaces, covariance et callbacks natifs ; il affiche `PASS`.
- `parser_selftest.c` vérifie le parseur binaire DEX : en-tête, tables, `encoded_array`, `code_item`, ULEB128/SLEB128 et rejet des buffers tronqués.

### 3.6 Test de fumée sur extensions réelles

Le moteur C11 peut être exercé sur de vrais APK d'extensions (accès réseau et compilateur C11 requis) :

```bash
python3 tools/apk_e2e/real_apk_e2e.py
```

Le script télécharge deux extensions depuis un index public dans un dossier de travail temporaire, extrait leurs `classes*.dex`, compile `tools/apk_e2e/real_apk_smoke.c` avec les sources du moteur (`DexParser`, `DexToClass`, `NativeStubs`, `JvmBackend`) et les objets bjvm déjà construits par `tools/bjvm_selftest/build_and_run.sh`, puis charge, instancie et interroge chaque source (métadonnées, `getFilterList()`, requête populaire `getPopularAnime(Int, Continuation)`). Les options `--work-dir`, `--dex-dir`, `--offline`, `--skip-fetch` et `--verbose` permettent de réutiliser un cache local. Les APK ne sont jamais versionnés.

## 4. Compilation automatique : GitHub Actions

Le workflow `.github/workflows/build-ios.yml` s'exécute :

- à chaque `push` sur `main` ;
- à chaque `pull_request` vers `main` ;
- manuellement via **Actions → Build iOS → Run workflow** (`workflow_dispatch`).

### 4.1 Étapes du workflow

1. `actions/checkout@v5`.
2. Téléchargement vérifié du runtime JVM : `bash scripts/fetch_jvm_runtime.sh` puis `--verify-only` (`jdk23.jar`, `kotlin-stdlib`, `kotlin-stdlib-jdk8`, `kotlinx-serialization-core/json`, `kotlinx-coroutines-core` dans `Resources/JvmRuntime`).
3. Auto-tests du moteur : `tools/bjvm_selftest/build_and_run.sh`, `tools/dex_to_class_selftest/run_selftest.sh`, `tools/jvm_backend_selftest/run_selftest.sh`, puis `parser_selftest.c` (parseur DEX seul) avec `-Wall -Wextra -Werror`. Un échec arrête le job avant la compilation Xcode.
4. Test de fumée sur extensions réelles : `python3 tools/apk_e2e/real_apk_e2e.py` (téléchargement de deux APK depuis l'index public, chargement des DEX, constructeur de source, `getFilterList()` et requête populaire). Un échec arrête le job.
5. Sélection du Xcode stable le plus récent installé (`/Applications/Xcode*.app`, hors bêta), affichage des versions (`xcodebuild -version`, `swift --version`, SDK disponibles) et contrôle que le SDK iPhoneOS est au moins iOS 26.
6. `brew install xcodegen`.
7. `xcodegen generate` puis `xcodebuild -list` (vérifie la présence du schéma `Tachianime`).
8. `xcodebuild -project Tachianime.xcodeproj -scheme Tachianime -resolvePackageDependencies`.
9. Compilation `Release`, SDK `iphoneos`, destination `generic/platform=iOS`, avec `ARCHS=arm64`, `ONLY_ACTIVE_ARCH=NO`, `CODE_SIGN_IDENTITY=""`, `CODE_SIGNING_ALLOWED=NO`, `CODE_SIGNING_REQUIRED=NO`, `-derivedDataPath build`.
10. En cas d'échec : publication des diagnostics du compilateur sous forme d'annotations (`::error`) et de l'extrait de journal dans le résumé du job, puis envoi des journaux `build.log` / `resolve.log` dans l'artefact `build-logs` (conservé 7 jours).
11. Empaquetage : `Payload/Tachianime.app` → `Tachianime-unsigned.ipa`, avec contrôle du binaire, de l'`Info.plist` et des JAR embarqués dans `JvmRuntime/`.
12. Publication de l'artefact **`Tachianime-unsigned-ipa`** (fichier `Tachianime-unsigned.ipa`, conservé 30 jours).

Le job s'exécute sur `macos-26-intel` et sélectionne le Xcode stable le plus récent installé par l'image du runner. Le SDK iPhoneOS doit être au moins iOS 26 : les blocs `#available(iOS 26.0, *)` référencent des symboles (`glassEffect`, `tabBarMinimizeBehavior`) qui n'existent que dans ce SDK, même s'ils ne s'exécutent que sur iOS 26. Si l'image ne fournit pas Xcode 26, l'étape « Toolchain versions » échoue avec un message explicite.

### 4.2 Récupérer l'IPA

- **Depuis GitHub** : ouvrir l'exécution du workflow (onglet *Actions* ou page de la *Pull request*), descendre jusqu'à la section *Artifacts* et télécharger `Tachianime-unsigned-ipa`. L'archive contient `Tachianime-unsigned.ipa`.
- **Avec GitHub CLI** :

```bash
gh run list --workflow "Build iOS" --limit 5
gh run download <run-id> -n Tachianime-unsigned-ipa
```

- **Relancer manuellement** : `gh workflow run "Build iOS"` ou via l'interface GitHub.

L'IPA n'est pas signé : iOS refuse de l'installer directement depuis Fichiers. Il faut passer par un installateur sur l'appareil (SideStore ou AltStore) ou le re-signer avec votre propre certificat.

## 5. Installation avec SideStore ou AltStore

SideStore et AltStore installent et re-signent les IPA sur l'appareil avec un compte Apple. Les deux nécessitent une configuration initiale (AltServer sur ordinateur ou serveur de jumelage SideStore) ; reportez-vous à leur documentation pour cette étape, qui ne dépend pas de Tachianime.

### 5.1 Préparer l'appareil

1. Transférez `Tachianime-unsigned.ipa` sur l'iPhone (AirDrop, iCloud Drive, email, câble…).
2. Vérifiez qu'iOS 17.0 ou plus récent est installé (Réglages → Général → Informations).
3. Activez le **mode Développeur** si l'application installée le demande : Réglages → Confidentialité et sécurité → Mode développeur, puis redémarrez et confirmez. Cette option n'apparaît qu'après le premier lancement d'une application signée avec un compte développeur.

### 5.2 Installer avec SideStore

1. Ouvrez SideStore et connectez votre compte Apple si ce n'est pas déjà fait.
2. Onglet **Mes apps** → bouton **+** → sélectionnez `Tachianime-unsigned.ipa`.
3. Confirmez l'installation. SideStore signe l'application et l'ajoute à l'écran d'accueil.
4. Au premier lancement, si iOS affiche un avertissement de développeur non approuvé : Réglages → Général → VPN et gestion de l'appareil → approuvez le certificat de développeur correspondant.
5. Autorisez le renouvellement en arrière-plan (SideStore → Réglages) pour que la signature soit prolongée automatiquement.

### 5.3 Installer avec AltStore

1. Connectez l'ordinateur exécutant AltServer au même réseau Wi-Fi (ou utilisez l'installation filaire).
2. Sur l'iPhone, ouvrez AltStore → **My Apps** → **+** → choisissez `Tachianime-unsigned.ipa`.
3. Saisissez votre identifiant Apple ; AltStore signe et installe l'application.
4. Laissez AltServer actif sur le réseau (ou utilisez le renouvellement via un serveur de jumelage) pour prolonger la signature tous les 7 jours.

### 5.4 Durée de signature

| Compte Apple | Durée de signature | Nombre d'applications |
| --- | --- | --- |
| Gratuit | 7 jours (à renouveler) | 3 applications au total, dont SideStore ou AltStore |
| Apple Developer Program (payant) | 1 an | Jusqu'à 100 identifiants d'appareil |

SideStore et AltStore gèrent le renouvellement automatique pendant que l'appareil est connecté au serveur de jumelage ou au réseau d'AltServer.

## 6. Premiers pas après installation

1. Au premier lancement, Tachianime crée sa base locale. L'écran Extensions démarre vierge : aucun dépôt ni extension n'est pré-enregistré.
2. Onglet **Explorer → Extensions → Dépôts** : ajoutez l'URL d'un dépôt `index.min.json`, installez une extension APK, puis, dans **Sources**, ouvrez-la pour parcourir les populaires, les derniers ajouts ou lancer une recherche.
3. Ouvrez une fiche et ajoutez l'animé à la bibliothèque, puis lancez un épisode.
4. Pour un tracker, allez dans **Plus → Trackers** (ou **Plus → Paramètres → Trackers → Comptes et synchronisation**) et renseignez les identifiants OAuth (voir le README, section « Trackers »).
5. Pour les sauvegardes : **Plus → Sauvegardes et stockage** (ou **Plus → Paramètres → Données → Sauvegardes**).

## 7. Dépannage

| Symptôme | Piste |
| --- | --- |
| `xcodebuild: error: The project ... does not contain a scheme named "Tachianime"` | Relancer `xcodegen generate` : le schéma partagé est défini dans `project.yml`. |
| Résolution SPM très lente ou interrompue | KSPlayer, FFmpegKit, LibTorrentSMP et OpenSSL-Package téléchargent des sources et des binaires volumineux. Relancer `xcodebuild -resolvePackageDependencies` ; vérifier l'espace disque (plusieurs Go pour `build/`). |
| Crash au lancement `Library not loaded: @rpath/OpenSSL.framework/OpenSSL` | `LibTorrent.framework` référence `OpenSSL.framework`, fourni par OpenSSL-Package 3.6.5000. Vérifier que `OpenSSL.framework` est présent dans `Tachianime.app/Frameworks/` (il est embarqué par Xcode via la dépendance de la cible). |
| `package requires a newer Swift tools version` ou erreur de compilation sur `glassEffect` / `tabBarMinimizeBehavior` | Le projet demande Xcode 26 ou plus récent (SDK iOS 26 et Swift 6.1+ pour GRDB 7.12). Sélectionner le Xcode stable le plus récent (`xcode-select -s /Applications/Xcode.app/Contents/Developer` ou l'équivalent versionné) ; en local, vérifier `xcodebuild -version` et `xcrun --sdk iphoneos --show-sdk-version`. |
| Échec de signature dans SideStore / AltStore | L'IPA est volontairement non signé ; vérifier le compte Apple, l'espace disponible (au moins 3 identifiants d'app gratuits) et la connexion au serveur de jumelage / AltServer. |
| Téléchargements en attente | Vérifier la connexion réseau ; si « Wi-Fi uniquement » est activé, se connecter à un réseau Wi-Fi. |
| Téléchargements qui ne se terminent pas après un passage en arrière-plan | Vérifier que l'adaptateur `TachianimeAppDelegate` est bien branché dans l'application (voir `docs/ARCHITECTURE.md`, section Sécurité et limites). |
| iCloud indisponible dans l'écran Sauvegardes | L'IPA non signé n'a pas d'entitlement iCloud. Utiliser « Exporter » puis la feuille de partage vers iCloud Drive / Fichiers. |
| Connexion tracker refusée | Vérifier l'identifiant client, le secret éventuel et l'URL de redirection `tachianime://oauth/<service>` déclarée chez le fournisseur (par exemple `tachianime://oauth/anilist`). Certains fournisseurs refusent les clients publics : lire le message d'erreur affiché. |
| Écran noir ou erreur de lecture vidéo | Vérifier que l'appareil n'est pas dans un état limitant Metal ou l'accélération matérielle ; relancer la lecture ou choisir une autre source / qualité. Les erreurs détaillées (KSPlayer, AVPlayer, flux torrent) apparaissent dans l'interface. |
| Échec des étapes « Verify C11 Dalvik engine » / « Verify DEX parser self-test » | Relancer localement les commandes de la section 3.5 pour voir l'erreur de compilation ou de test ; vérifier que `python3` et un compilateur C11 (`cc`) sont disponibles. |
| Défi Cloudflare bloquant dans une source | Le shim tente une résolution silencieuse puis ouvre automatiquement la feuille WebView interactive ; validez le défi, touchez « Terminé », puis relancez l'action. Le bouton WebView d'une source ou d'une extension permet aussi d'ouvrir la page manuellement. |
| Installation d'une extension APK refusée | Vérifier que l'index du dépôt est accessible, que l'URL `apk` relative est correcte et que l'archive est un APK valide contenant `classes.dex` ; le message d'erreur français affiché dans l'application précise la cause. |
| Extension APK installée mais catalogue vide ou erreur Dalvik | Ouvrir l'extension puis relancer l'action ; les limites connues du moteur sont décrites dans `docs/EXTENSIONS.md` (sections 13 et 14). |

## 8. Notes de licence

Tachianime est publié sous licence MIT (voir `LICENSE`). Plusieurs dépendances SPM ont leurs propres licences, à respecter avant toute redistribution :

- `KSPlayer` 2.3.4 (kingslay/KSPlayer) est distribué sous **GPL v3** (une licence LGPL commerciale distincte existe auprès de l'auteur) ; `FFmpegKit` (kingslay/FFmpegKit), résolu par KSPlayer, publie son dépôt sous **GPL v3** et embarque FFmpeg/libass. La combinaison d'une application MIT avec ces composants GPL v3 impose de respecter la GPL v3 pour le binaire distribué.
- `LibTorrentSMP` (XITRIX/LibTorrentSMP, produit `LibTorrentSPM`) ne déclare pas de fichier de licence dans son dépôt ; vérifier les conditions auprès de l'auteur avant diffusion.
- `OpenSSL-Package` (krzyzanowskim/OpenSSL-Package, produit `OpenSSL`, OpenSSL 3.6.5) est distribué sous licence **Apache 2.0**.
- GRDB.swift, Nuke, SwiftSoup, Kanna, ZIPFoundation, Alamofire, CryptoSwift, UIImageColors et KeychainAccess sont sous licence MIT ; SwiftProtobuf est sous licence Apache 2.0.
