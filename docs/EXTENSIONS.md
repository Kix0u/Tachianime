# Tachianime — Guide des extensions JavaScript

Tachianime exécute **toutes les extensions sur l'appareil**, sans serveur intermédiaire. Une extension est un fichier JavaScript autonome, installé depuis un dépôt (index JSON) ou depuis une URL directe, puis exécuté dans un contexte **JavaScriptCore** dédié, sur une file d'exécution en arrière-plan. Les fonctions natives exposées (`http`, `html`, `webview`, `crypto`, `preferences`) sont **synchrones** du point de vue du script : elles bloquent uniquement la file de l'extension, jamais l'interface.

Ce document décrit le format exact attendu par le moteur de Tachianime (version 1).

---

## 1. Dépôts d'extensions

Un dépôt est un fichier JSON (généralement `index.min.json`) accessible en HTTP(S) :

```json
{
  "name": "Dépôt de démonstration Tachianime",
  "version": 1,
  "extensions": [
    {
      "id": "openarchive",
      "name": "Open Toon Archive",
      "version": "1.0.0",
      "lang": "en",
      "nsfw": false,
      "icon": "https://exemple.org/icone.png",
      "summary": "Films d'animation du domaine public.",
      "script": "bundled://openarchive.js",
      "sha256": "facultatif : empreinte hexadécimale du fichier JS"
    }
  ]
}
```

| Champ | Obligatoire | Rôle |
| --- | --- | --- |
| `name` | non | Nom du dépôt (affiché dans le gestionnaire d'extensions). |
| `version` | non | Version du format de dépôt (entier). |
| `extensions[].id` | oui | Identifiant unique de l'extension (minuscules, sans espace de préférence). Il doit être **identique** au `id` déclaré dans le script. |
| `extensions[].name` | oui | Nom affiché. |
| `extensions[].version` | non | Version logique, par défaut `1.0.0`. |
| `extensions[].lang` | non | Code de langue (`fr`, `en`, …), par défaut `fr` dans l'index. |
| `extensions[].nsfw` | non | `true` masque l'extension et ses résultats quand « Masquer le contenu NSFW » est actif. |
| `extensions[].icon` | non | URL d'image distante. |
| `extensions[].summary` | non | Description courte. |
| `extensions[].script` | oui | URL absolue (`https://…`), relative à l'index (`scripts/mon-ext.js`, `./mon-ext.js`), ou `bundled://fichier.js` pour le dépôt embarqué. |
| `extensions[].sha256` | non | Si présent, le moteur vérifie l'empreinte SHA-256 du fichier téléchargé avant installation. |

**Résolution des URL** : une URL relative est résolue par rapport à l'URL de l'index (par exemple `https://exemple.org/repo/index.min.json` + `ext/mon-ext.js` → `https://exemple.org/repo/ext/mon-ext.js`).

### Installation

- **Depuis un dépôt** : ajouter l'URL de l'index dans *Explorer → Extensions → Dépôts*, puis installer une extension en un geste. Le script est téléchargé (30 s de délai maximal), vérifié (SHA-256 éventuel), validé dans un contexte temporaire, puis stocké localement avec ses métadonnées.
- **Depuis un script isolé** : fournir directement l'URL HTTPS d'un fichier `.js`. Le moteur lit son `id`, `name`, `version` et `lang` dans la déclaration avant de l'enregistrer.
- **Mise à jour** : le script est retéléchargé depuis le dépôt ou son URL d'origine ; les préférences de l'extension sont conservées.
- **Désinstallation** : le script et ses préférences stockées sont supprimés.

Le dépôt de démonstration est embarqué dans l'application (identifiant interne `bundled://tachianime-demo-repo`). Il est enregistré au premier lancement et ses deux extensions sont installées automatiquement.

---

## 2. Structure d'un script d'extension

Le script est évalué une seule fois par contexte, puis ses fonctions sont appelées à la demande. Il doit enregistrer sa définition avec `registerExtension({...})` (l'affectation de `globalThis.extension = {...}` est également acceptée à titre de secours).

```js
registerExtension({
  id: 'mon-extension',
  name: 'Mon extension',
  version: '1.0.0',
  lang: 'fr',
  baseUrl: 'https://exemple.org',
  supportsLatest: true,

  filters: [
    {
      id: 'genre',
      name: 'Genre',
      type: 'select',
      defaultValue: '',
      options: [
        { value: '', label: 'Tous' },
        { value: 'action', label: 'Action' }
      ]
    }
  ],

  popular: function (page) {
    return { anime: [], hasNextPage: false };
  },

  latest: function (page) {
    return { anime: [], hasNextPage: false };
  },

  search: function (query, filters, page) {
    return { anime: [], hasNextPage: false };
  },

  details: function (anime) {
    return { url: anime.url, title: anime.title };
  },

  episodes: function (anime) {
    return [];
  },

  videos: function (episode) {
    return [];
  },

  recommendations: function (anime) {
    return [];
  }
});
```

### Règles importantes

- **Fonctions synchrones uniquement.** N'utilisez pas `async`, `await`, `Promise`, `setTimeout` ni `fetch`. Toutes les fonctions natives (`http.get`, `webview.solve`, …) renvoient directement leur résultat. Si une fonction renvoie une Promise, le moteur lève l'erreur « Les fonctions d'extension doivent être synchrones ».
- **Pas de globals navigateur.** Le contexte est un JavaScriptCore pur : `window`, `document`, `fetch`, `XMLHttpRequest`, `URL`, `atob`/`btoa`, `localStorage` et `console` n'existent pas. Utilisez `http.*`, `html.parse`, `utils.joinUrl`, `crypto.base64Encode/Decode`, `utils.log` et `preferences`.
- **Résultats sérialisables en JSON.** Retournez des objets/tableaux/chaînes/nombres/booléens. Les valeurs `undefined` deviennent `null`. Les fonctions et valeurs non finies sont ignorées.
- Les dates peuvent être fournies en chaîne ISO 8601 (`"2024-03-01"`), en texte (`"2 days ago"`, `"il y a 3 heures"`) ou en timestamp Unix (secondes ou millisecondes).
- Les URL d'images, de vidéos et de sous-titres doivent être absolues (`https://…`). Les URL commençant par `//` sont complétées en `https://`.

### Fonctions

| Fonction | Arguments | Retour attendu |
| --- | --- | --- |
| `popular(page)` | `page` : entier ≥ 1 | `{ anime: [Anime], hasNextPage: Bool }` |
| `latest(page)` | `page` : entier ≥ 1 | `{ anime: [Anime], hasNextPage: Bool }` — requis si `supportsLatest` n'est pas `false`. |
| `search(query, filters, page)` | `query` : chaîne (peut être vide) ; `filters` : objet `{ idFiltre: valeur }` ; `page` | `{ anime: [Anime], hasNextPage: Bool }` |
| `details(anime)` | `anime` : objet `Anime` (voir ci-dessous) | Un objet `Anime` complété (même `url`). |
| `episodes(anime)` | `anime` : objet `Anime` | `[Episode]` |
| `videos(episode)` | `episode` : `{ url, number, title, animeUrl, animeTitle, scanlator? }` | `[Source]` (ou `{ sources: [...] }`, `{ videos: [...] }`, `{ hosters: [{ name, videos: [...] }] }`) |
| `recommendations(anime)` | `anime` : objet `Anime` | `[Anime]` — facultatif. |

Une fonction absente (autre que `recommendations`) produit une erreur claire pour l'utilisateur. `latest` est facultatif si `supportsLatest` vaut `false` ou est omis.

### Filtres (`filters`)

Chaque filtre est un objet :

```js
{
  id: 'statut',              // identifiant transmis dans filters
  name: 'Statut',            // libellé affiché
  type: 'select',            // 'select' | 'text' | 'checkbox' | 'tri-state'
  defaultValue: '',          // facultatif
  placeholder: 'Rechercher…',// facultatif (type text)
  options: [                 // requis pour 'select' (et utile pour 'tri-state')
    { value: '', label: 'Tous' },
    { value: 'en-cours', label: 'En cours' }
  ]
}
```

Valeurs transmises à `search` : chaîne pour `select`/`text`, `"true"`/`"false"` pour `checkbox`, `""`/`"include"`/`"exclude"` pour `tri-state`. Les options peuvent aussi être de simples chaînes (`["Action", "Comédie"]`), normalisées automatiquement en `{ value, label }`.

---

## 3. Schémas de données

### `Anime`

```js
{
  url: 'identifiant-unique-dans-la-source', // obligatoire (sert de clé)
  title: 'Titre',
  thumbnail: 'https://…',   // facultatif
  banner: 'https://…',      // facultatif (par défaut : thumbnail)
  description: 'Synopsis…', // facultatif
  genres: ['Action', 'Drame'],
  status: 'ongoing',        // ongoing | completed | hiatus | cancelled | unknown
  studio: 'Studio',         // facultatif
  year: 2024,               // facultatif
  alternativeTitles: [],    // facultatif
  malId: 12345,             // facultatif (MyAnimeList)
  anilistId: 67890          // facultatif (AniList)
}
```

`status` accepte aussi les libellés courants (`"RELEASING"`, `"FINISHED"`, `"Currently Airing"`, `"En cours"`, …) et les normalise. Les genres peuvent être un tableau ou une chaîne séparée par des virgules.

### `Episode`

```js
{
  url: 'identifiant-unique-de-l-episode', // obligatoire
  number: 1,                               // nombre ; par défaut l'ordre de la liste
  title: 'Épisode 1',                      // facultatif
  scanlator: 'Groupe',                     // facultatif
  dateUpload: '2024-03-01',                // facultatif
  thumbnail: 'https://…',                  // facultatif
  filler: false                            // facultatif
}
```

### `Source` (vidéo)

```js
{
  url: 'https://cdn.exemple.org/video/master.m3u8', // obligatoire (http/https)
  quality: '1080p',            // facultatif, défaut « Auto »
  server: 'Serveur 1',         // facultatif
  type: 'hls',                 // hls | mp4 | mkv | webm | mov | ts | ogv — déduit de l'URL si omis
  headers: {                   // facultatif
    'Referer': 'https://exemple.org/',
    'User-Agent': '…'
  },
  subtitles: [                 // facultatif
    {
      url: 'https://cdn.exemple.org/subs/fr.vtt',
      lang: 'fr',
      label: 'Français',
      format: 'vtt'            // srt | vtt | ass | ssa | …
    }
  ]
}
```

- Les URL invalides, non HTTP(S) ou vides sont ignorées.
- Les sources `.m3u8` sont lues en streaming par le lecteur HLS natif (AVPlayer) ; les `.mp4`/`.mov`/`.m4v` également. Les `.mkv`, `.webm`, `.ogv`, les playlists HLS téléchargées hors-ligne et les sous-titres `.ass`/`.ssa` passent par le moteur MPV (FFmpeg + libass) embarqué.
- Les en-têtes `Referer`/`User-Agent`/`Cookie` sont transmis au lecteur et au gestionnaire de téléchargements.
- Les sous-titres externes sont téléchargés et associés à la source.

---

## 4. API native exposée aux scripts

Toutes les fonctions ci-dessous sont **synchrones** et lèvent une exception JavaScript (`throw`) en cas d'échec. Vous pouvez les entourer de `try/catch`.

### 4.1 `http`

```js
var res = http.get('https://exemple.org/catalogue?page=1', {
  headers: { 'Accept': 'application/json', 'Referer': 'https://exemple.org/' },
  timeout: 30 // secondes, 5 à 120
});
// res = { status: 200, url: 'https://…', headers: { … }, body: '…' }

var data = http.getJSON('https://exemple.org/api/liste'); // JSON.parse(res.body)

var post = http.post('https://exemple.org/api/recherche', { q: 'naruto' }, {
  headers: { 'Content-Type': 'application/json' }
});
var json = http.postJSON('https://exemple.org/api/recherche', { q: 'naruto' });
```

- `http.get(url, options?)` / `http.post(url, body, options?)` : `options` accepte `headers` (objet de chaînes), `timeout` (secondes, 30 par défaut) et, pour `request`, `body`.
- `body` peut être une chaîne ou un objet (sérialisé en JSON). Sans `Content-Type` explicite, un corps ressemblant à du JSON est envoyé en `application/json`, sinon en formulaire.
- `http.getJSON` et `http.postJSON` renvoient directement l'objet JSON désérialisé et lèvent une erreur si le corps n'est pas du JSON valide.
- Le moteur suit les redirections, conserve les cookies résolus par `webview.solve` (stockage de cookies partagé) et n'échoue pas sur les statuts HTTP non 2xx : vérifiez `res.status`.
- Un `User-Agent` mobile Safari et `Accept-Language: fr-FR,fr;q=0.9,en;q=0.8` sont ajoutés par défaut si vous ne les fournissez pas.

### 4.2 `html`

Analyse le HTML avec un parseur DOM natif (sélecteurs CSS complets, gestion des entités, résolution d'URL de base) :

```js
var doc = html.parse(res.body, 'https://exemple.org/');
var cards = doc.select('div.card');            // tableau d'éléments
var first = doc.selectFirst('h1.titre');       // élément ou null
var link = first ? first.attr('href') : null;  // chaîne ou null
var abs  = first ? first.attr('abs:href') : null; // URL absolue si baseUrl fournie
var title = first ? first.text() : '';
var raw = first ? first.html() : '';
```

Méthodes d'un élément :

| Méthode | Retour |
| --- | --- |
| `select(css)` | Tableau d'éléments correspondant au sélecteur. |
| `selectFirst(css)` | Premier élément correspondant, ou `null`. |
| `text()` | Texte de l'élément et de ses descendants, espaces normalisés. |
| `ownText()` | Texte propre à l'élément (sans ses enfants). |
| `html()` | HTML interne de l'élément. |
| `attr(name)` | Valeur de l'attribut, ou `null` s'il est absent. `abs:href`, `abs:src`… renvoient l'URL absolue résolue avec `baseUrl`. |
| `hasAttr(name)` | Booléen. |
| `hasClass(name)` | Booléen. |

> **Durée de vie** : les éléments HTML ne sont valables que pendant **un seul appel** de fonction d'extension. Ne les stockez pas dans `preferences` ni dans des variables globales réutilisées plus tard ; extrayez les chaînes nécessaires immédiatement.

Un sélecteur CSS invalide ou un élément expiré lève une erreur explicite.

### 4.3 `webview` — résolution des défis navigateur

Pour les sites protégés par Cloudflare ou un interstitiel JavaScript, chargez la page dans une `WKWebView` invisible sur l'appareil :

```js
try {
  var page = webview.solve('https://exemple.org/protege', {
    timeout: 45,                  // secondes (5 à 120), 45 par défaut
    waitFor: 'document.querySelector(".contenu") !== null', // expression JS facultative
    userAgent: '…',               // facultatif
    headers: { 'Accept-Language': 'fr-FR,fr;q=0.9' } // en-têtes du premier chargement
  });

  // page = {
  //   url: 'https://exemple.org/protege',
  //   html: '<!doctype html>…',
  //   cookies: 'cf_clearance=…; autre=valeur',
  //   userAgent: '…',
  //   cookieList: [{ name, value, domain, path }]
  // }

  var suite = http.get('https://exemple.org/api/donnees', {
    headers: { 'Cookie': page.cookies, 'Referer': page.url }
  });
} catch (e) {
  utils.log('Défi non résolu : ' + e.message);
}
```

- `webview.solve(url, options?)` (alias `webview.get`) retourne la page après disparition des défis détectés (Cloudflare, « Just a moment… », « Checking your browser », « Vérification… », DDoS-Guard, CAPTCHA d'interstitiel, etc.). Le moteur interroge la page toutes les 1,2 s environ.
- Les cookies obtenus sont aussi recopiés dans le stockage HTTP partagé : les appels `http.*` suivants les envoient automatiquement. La `WKWebView` utilise le stockage de données web par défaut, donc les défis déjà résolus sont réutilisés.
- `waitFor` est une expression JavaScript évaluée dans la page ; la résolution attend qu'elle soit vraie (en plus de la disparition du défi).
- La WebView est invisible et non interactive ; les fenêtres surgissantes sont bloquées. Un délai trop court lève une erreur de délai d'attente.
- Cette fonction ne garantit pas la résolution d'un CAPTCHA interactif ; en cas d'échec, l'extension doit remonter une erreur claire.

### 4.4 `crypto`

```js
crypto.md5('texte');                 // hexadécimal minuscule
crypto.sha1('texte');
crypto.sha256('texte');
crypto.hmacSHA256('texte', 'clé');   // hexadécimal
crypto.base64Encode('texte');        // chaîne Base64
crypto.base64Decode('dGV4dGU=');     // chaîne UTF-8
```

Les entrées sont converties en UTF-8. `base64Decode` lève une erreur si la chaîne est invalide.

### 4.5 `preferences`

Stockage clé/valeur persistant, propre à chaque extension (valeurs JSON : chaînes, nombres, booléens, tableaux, objets) :

```js
preferences.set('qualite', '1080p');
preferences.set('serveur', { nom: 'principal', priorite: 1 });
var q = preferences.get('qualite', 'Auto'); // 'Auto' si absent
preferences.remove('serveur');
var tout = preferences.all();               // objet de toutes les clés
preferences.clear();                        // supprime toutes les clés
```

Les préférences sont conservées lors des mises à jour et supprimées à la désinstallation. Elles ne sont pas exportées dans les sauvegardes.

### 4.6 `utils`

```js
utils.log('Message', { info: 1 });       // journal de diagnostic (Xcode / console)
utils.now();                              // timestamp en millisecondes
utils.joinUrl('https://a/b/index.min.json', 'scripts/ext.js'); // → https://a/b/scripts/ext.js
utils.decodeEntities('Tom &amp; Jerry &#233;');                // → Tom & Jerry é
utils.parseM3U8(playlistText, baseUrl);   // → [{ url, duration }]
```

`joinUrl(base, part)` gère les URL absolues, les URL commençant par `//`, les chemins absolus (`/x`) et les chemins relatifs. `parseM3U8` extrait les segments d'une playlist HLS et résout chaque URI par rapport à `baseUrl` (facultatif).

---

## 5. Exemple complet : extension HTML

```js
(function () {
  'use strict';

  var BASE = 'https://exemple.org';

  function toAnime(el) {
    var link = el.selectFirst('a');
    var img = el.selectFirst('img');
    if (!link) return null;
    return {
      url: link.attr('href') || '',
      title: link.text().trim() || 'Sans titre',
      thumbnail: img ? img.attr('data-src') || img.attr('src') : null,
      description: el.selectFirst('p.synopsis') ? el.selectFirst('p.synopsis').text() : ''
    };
  }

  function parseList(htmlText) {
    var doc = html.parse(htmlText, BASE + '/');
    var items = [];
    doc.select('article.animé').forEach(function (el) {
      var item = toAnime(el);
      if (item && item.url) items.push(item);
    });
    var next = doc.selectFirst('a.page-suivante');
    return { anime: items, hasNextPage: !!next };
  }

  registerExtension({
    id: 'exemple-html',
    name: 'Exemple HTML',
    version: '1.0.0',
    lang: 'fr',
    baseUrl: BASE,
    supportsLatest: true,
    filters: [
      {
        id: 'genre',
        name: 'Genre',
        type: 'select',
        defaultValue: '',
        options: [
          { value: '', label: 'Tous' },
          { value: 'action', label: 'Action' }
        ]
      }
    ],

    popular: function (page) {
      var res = http.get(BASE + '/populaires?page=' + page, { timeout: 20 });
      if (res.status !== 200) throw new Error('HTTP ' + res.status);
      return parseList(res.body);
    },

    latest: function (page) {
      var res = http.get(BASE + '/nouveautes?page=' + page);
      return parseList(res.body);
    },

    search: function (query, filters, page) {
      var url = BASE + '/recherche?q=' + encodeURIComponent(query) + '&page=' + page;
      if (filters && filters.genre) url += '&genre=' + encodeURIComponent(filters.genre);
      return parseList(http.get(url).body);
    },

    details: function (anime) {
      var doc = html.parse(http.get(anime.url).body, BASE + '/');
      var poster = doc.selectFirst('img.poster');
      return {
        url: anime.url,
        title: doc.selectFirst('h1') ? doc.selectFirst('h1').text() : anime.title,
        thumbnail: poster ? poster.attr('src') : anime.thumbnail,
        description: doc.selectFirst('div.synopsis') ? doc.selectFirst('div.synopsis').text() : '',
        genres: doc.select('ul.genres li').map(function (li) { return li.text(); }),
        status: 'ongoing'
      };
    },

    episodes: function (anime) {
      var doc = html.parse(http.get(anime.url).body, BASE + '/');
      return doc.select('ul.episodes a').map(function (a, index) {
        return {
          url: a.attr('href'),
          number: parseFloat(a.attr('data-numero')) || (index + 1),
          title: a.text()
        };
      });
    },

    videos: function (episode) {
      var doc = html.parse(http.get(episode.url).body, BASE + '/');
      var sources = [];
      doc.select('source[data-src]').forEach(function (el) {
        sources.push({
          url: el.attr('data-src'),
          quality: el.attr('data-qualite') || 'Auto',
          type: el.attr('type') === 'application/x-mpegURL' ? 'hls' : 'mp4',
          headers: { 'Referer': BASE + '/' }
        });
      });
      var track = doc.selectFirst('track[kind="subtitles"]');
      if (track && sources.length) {
        sources[0].subtitles = [{ url: track.attr('src'), lang: 'fr', label: 'Français', format: 'vtt' }];
      }
      if (!sources.length) throw new Error('Aucune source vidéo trouvée.');
      return sources;
    }
  });
})();
```

---

## 6. Extensions de démonstration incluses

Le dépôt embarqué contient deux extensions fonctionnelles, prêtes à l'emploi et documentées ici comme exemples réels :

1. **Open Toon Archive** (`openarchive.js`) — interroge l'API publique d'Internet Archive (`advancedsearch.php` et `/metadata/{id}`) pour parcourir des films d'animation et dessins animés du domaine public. Filtres : collection et décennie. Les fichiers vidéo d'un même film sont regroupés en sources de qualités différentes ; les sous-titres détectés (`.srt`, `.vtt`, `.ass`, `.ssa`) sont associés.
2. **Blender Open Movies** (`blenderopen.js`) — catalogue statique de huit films d'animation libres (Elephants Dream, Sintel, Tears of Steel, Big Buck Bunny, Cosmos Laundromat, Spring, Charge, Coffee Run) avec plusieurs qualités, formats MP4/MOV/MKV/WebM et un flux HLS de démonstration. Sert d'exemple de catalogue hors ligne avec filtres genre/format, pagination, épisodes multiples (film + bande-annonce) et recommandations.

Leur code source se trouve dans `TachianimeKit/Sources/TachianimeKit/Resources/ExtensionRepo/`. Inspectez-le pour des exemples concrets de `registerExtension`, `http.getJSON`, `html.parse`, `utils.decodeEntities` et du schéma de sources.

---

## 7. Sécurité et bonnes pratiques

- **Confiance** : un script d'extension s'exécute avec les capacités réseau de l'application et accède à ses propres préférences. Il ne peut pas lire vos fichiers, votre bibliothèque ni vos jetons de trackers. N'installez que des scripts provenant de dépôts de confiance et relisez le code avant d'ajouter une URL personnalisée.
- **SHA-256** : fournissez une empreinte dans l'index pour garantir l'intégrité du script ; l'installation échoue si elle ne correspond pas.
- **HTTPS** : privilégiez les dépôts et scripts en HTTPS. Les URL HTTP sont acceptées pour certaines sources mais exposent le contenu aux interceptions.
- **Erreurs** : lancez des erreurs (`throw new Error('message clair')`) plutôt que de renvoyer des données vides silencieuses ; l'interface affiche le message à l'utilisateur.
- **Performance** : paginez par 20 à 30 éléments, mettez en cache les requêtes coûteuses dans `preferences` avec une date d'expiration, et évitez les appels `webview.solve` systématiques (ils sont lents).
- **Limites** : requêtes HTTP 5 à 120 s (30 s par défaut), WebView 5 à 120 s (45 s par défaut), réponses HTTP chargées en mémoire. Évitez de télécharger des vidéos via `http.get` : renvoyez leurs URL au lecteur.

---

## 8. Tester et publier une extension

1. **Développement local** : écrivez le script, vérifiez la syntaxe avec `node --check mon-ext.js`.
2. **Test du catalogue** : hébergez l'index et le script sur un serveur HTTPS (GitHub Pages, archive statique, etc.), ajoutez l'URL de l'index dans l'application, installez l'extension et testez recherche, détails, épisodes et lecture.
3. **Test hors application** : vous pouvez simuler le pont natif dans Node en fournissant `__tachianimeNativeCall(action, payloadJSON)` (voir le bootstrap du moteur) ou tester les fonctions pures directement.
4. **Publication** : publiez `index.min.json` et les fichiers `.js`. Incrémentez `version` et `sha256` à chaque modification ; les utilisateurs peuvent alors mettre à jour l'extension depuis le gestionnaire d'extensions.
