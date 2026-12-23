/*
 * Tachianime demo extension — Open Toon Archive
 * Streaming catalog backed by the Internet Archive public-domain animation collections.
 * All bridge calls are synchronous by design (see docs/EXTENSIONS.md).
 */
(function () {
  'use strict';

  var BASE = 'https://archive.org';
  var UA = 'Tachianime/1.0 (iPhone; iOS) OpenArchiveExtension';
  var PAGE_SIZE = 24;
  var VIDEO_EXTS = ['mp4', 'm4v', 'webm', 'mkv', 'ogv', 'mov'];
  var SUBTITLE_EXTS = ['srt', 'vtt', 'ass', 'ssa'];
  var KNOWN_LANGUAGES = ['en', 'fr', 'es', 'de', 'it', 'pt', 'ru', 'ja', 'ar', 'zh', 'ko', 'nl', 'pl', 'sv', 'no', 'da', 'fi', 'cs', 'el', 'he', 'hu', 'id', 'ro', 'tr', 'uk', 'vi', 'th', 'hi'];
  var GROUP_NOISE = [
    'ia', '512kb', '256kb', '128kb', '64kb', '512k', '256k', '128k', '64k', '1mb', '2mb',
    'h264', 'x264', 'h265', 'hevc', 'mpeg4', 'mpeg', 'mp4', 'webm', 'mkv', 'ogv', 'mov',
    'hd', 'sd', 'high', 'low', 'medium', 'full', 'final', 'stereo', 'surround', '2k', '4k',
    '1080p', '720p', '480p', '360p', '240p', '144p', '1024', '512', '256', '128', '2048',
    '1608', '800', '1080', '720', 'youtube', 'derived'
  ];
  var BASE_QUERY = 'mediatype:movies AND (collection:animationandcartoons OR collection:classic_cartoons OR collection:short_films) AND -collection:television AND -collection:moviesandfilms';

  function ensureArray(value) {
    if (value === null || value === undefined) return [];
    return Array.isArray(value) ? value : [value];
  }

  function textOf(value) {
    if (value === null || value === undefined) return '';
    if (Array.isArray(value)) {
      return value.map(textOf).filter(function (s) { return !!s; }).join(' ');
    }
    if (typeof value === 'object') return '';
    return String(value);
  }

  function stripHtml(value) {
    var s = textOf(value);
    if (!s) return '';
    if (s.indexOf('<') !== -1) {
      try {
        var node = html.parse('<div>' + s + '</div>').selectFirst('div');
        s = node ? node.text() : s.replace(/<[^>]*>/g, ' ');
      } catch (e) {
        s = s.replace(/<[^>]*>/g, ' ');
      }
    }
    return utils.decodeEntities(s).replace(/\s+/g, ' ').trim();
  }

  function trimSlash(url) {
    return String(url).replace(/\/+$/, '');
  }

  function identifierOf(value) {
    var s = textOf(value).trim();
    if (!s) return '';
    var hash = s.indexOf('#');
    if (hash !== -1) s = s.slice(0, hash);
    s = s.replace(/^https?:\/\/(www\.)?archive\.org\/(details|metadata|download)\//i, '');
    try { s = decodeURIComponent(s); } catch (e) { /* keep raw value */ }
    return s.replace(/^\/+|\/+$/g, '');
  }

  function episodeRef(episode) {
    var raw = textOf(episode && episode.url).trim();
    var hash = raw.indexOf('#');
    if (hash === -1) {
      return { identifier: identifierOf(raw), key: '' };
    }
    return {
      identifier: identifierOf(raw.slice(0, hash)),
      key: raw.slice(hash + 1)
    };
  }

  function thumbnailURL(identifier) {
    return BASE + '/services/img/' + encodeURIComponent(identifier);
  }

  function downloadURL(identifier, fileName) {
    var parts = String(fileName).split('/').map(function (part) {
      return encodeURIComponent(part);
    });
    return BASE + '/download/' + encodeURIComponent(identifier) + '/' + parts.join('/');
  }

  function metadataURL(identifier) {
    return BASE + '/metadata/' + encodeURIComponent(identifier);
  }

  function cleanQuery(query) {
    return String(query || '')
      .replace(/[\\":()\[\]{}^~*?!+]/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();
  }

  function buildQuery(query, filters) {
    filters = filters || {};
    var q = BASE_QUERY;
    if (filters.collection === 'short_films') {
      // Every short film also belongs to the moviesandfilms collection, so the default
      // exclusion would always return zero results.
      q = 'mediatype:movies AND collection:short_films AND -collection:television';
    } else if (filters.collection && /^[a-z_]+$/.test(filters.collection)) {
      q += ' AND collection:' + filters.collection;
    }
    if (filters.decade && /^\d{4}$/.test(filters.decade)) {
      var start = parseInt(filters.decade, 10);
      q += ' AND year:[' + start + ' TO ' + (start + 9) + ']';
    }
    var cleaned = cleanQuery(query);
    if (cleaned) {
      q += ' AND (title:(' + cleaned + ') OR description:(' + cleaned + '))';
    }
    return q;
  }

  function searchURL(query, filters, page, sort) {
    var parts = [];
    parts.push('q=' + encodeURIComponent(buildQuery(query, filters)));
    var fields = ['identifier', 'title', 'description', 'year', 'subject', 'downloads', 'creator', 'publicdate'];
    fields.forEach(function (field) {
      parts.push('fl%5B%5D=' + field);
    });
    parts.push('rows=' + PAGE_SIZE);
    parts.push('page=' + page);
    if (sort) parts.push('sort%5B%5D=' + encodeURIComponent(sort));
    parts.push('output=json');
    return BASE + '/advancedsearch.php?' + parts.join('&');
  }

  function parseYear(value) {
    var raw = textOf(value);
    if (!raw) return undefined;
    var match = /(\d{4})/.exec(raw);
    if (!match) return undefined;
    var year = parseInt(match[1], 10);
    return year > 1800 && year < 2100 ? year : undefined;
  }

  function parseGenres(value) {
    var out = [];
    ensureArray(value).forEach(function (entry) {
      String(entry).split(/[;,]/).forEach(function (part) {
        var label = part.trim();
        if (label && out.indexOf(label) === -1) out.push(label);
      });
    });
    return out.slice(0, 10);
  }

  function docToAnime(doc) {
    if (!doc) return null;
    var identifier = textOf(doc.identifier).trim();
    if (!identifier) return null;
    var dto = {
      url: identifier,
      title: textOf(doc.title).trim() || identifier,
      thumbnail: thumbnailURL(identifier),
      banner: thumbnailURL(identifier),
      description: stripHtml(doc.description),
      genres: parseGenres(doc.subject),
      status: 'completed',
      studio: textOf(doc.creator).trim() || 'Internet Archive',
      year: parseYear(doc.year) || parseYear(doc.publicdate)
    };
    return dto;
  }

  function fetchMetadata(identifier) {
    var response = http.get(metadataURL(identifier), {
      headers: { 'Accept': 'application/json', 'User-Agent': UA },
      timeout: 30
    });
    if (response.status < 200 || response.status >= 300) {
      throw new Error('Archive.org a répondu HTTP ' + response.status + ' pour « ' + identifier + ' ».');
    }
    var data = JSON.parse(response.body);
    if (!data || typeof data !== 'object') {
      throw new Error('Métadonnées introuvables pour « ' + identifier + ' ».');
    }
    return data;
  }

  function groupsFromMetadata(meta, identifier) {
    var files = ensureArray(meta && meta.files);
    var map = {};
    var order = [];
    files.forEach(function (file) {
      var name = textOf(file && file.name);
      if (!name) return;
      var lower = name.toLowerCase();
      if (lower.indexOf('.ia.') !== -1) return;
      var ext = lower.split('.').pop();
      if (VIDEO_EXTS.indexOf(ext) === -1) return;
      var size = parseInt(textOf(file && file.size), 10);
      if (!isNaN(size) && size > 0 && size < 1000000) return;
      var key = groupKeyForFile(name);
      if (!map[key]) {
        map[key] = [];
        order.push(key);
      }
      map[key].push({
        name: name,
        size: isNaN(size) ? 0 : size,
        height: parseInt(textOf(file && file.height), 10) || 0,
        format: textOf(file && file.format),
        ext: ext
      });
    });
    return order.map(function (key) {
      var list = map[key].slice().sort(function (a, b) { return b.size - a.size; });
      return { key: key, files: list, identifier: identifier };
    });
  }

  function groupKeyForFile(name) {
    var base = String(name).toLowerCase().replace(/\.[a-z0-9]+$/, '');
    base = base.replace(/[_\-\s.]+/g, ' ');
    var parts = base.split(' ').filter(function (part) {
      return part && GROUP_NOISE.indexOf(part) === -1;
    });
    if (!parts.length) parts = base.split(' ').filter(Boolean);
    var key = parts.join('').replace(/[^a-z0-9]+/g, '');
    return key || 'main';
  }

  function prettyFileName(name) {
    var base = String(name).replace(/\.[a-z0-9]+$/i, '');
    base = base.replace(/[_]+/g, ' ').replace(/\s+/g, ' ').trim();
    return base || 'Vidéo';
  }

  function qualityFor(file, used) {
    var label = '';
    if (file.height > 0) label = String(file.height) + 'p';
    if (!label) {
      var match = /(2160|1440|1080|720|480|360|240|144)p/i.exec(file.name);
      if (match) label = match[1] + 'p';
    }
    if (!label) {
      if (/1080/i.test(file.name)) label = '1080p';
      else if (/720/i.test(file.name)) label = '720p';
      else if (/480/i.test(file.name)) label = '480p';
      else if (/360/i.test(file.name)) label = '360p';
    }
    if (!label) label = 'Auto';
    var lower = file.name.toLowerCase();
    if (lower.indexOf('surround') !== -1) label += ' surround';
    else if (lower.indexOf('stereo') !== -1) label += ' stereo';
    if (used[label]) {
      var candidate = label + ' (' + file.ext.toUpperCase() + ')';
      if (used[candidate]) {
        var index = 2;
        while (used[candidate + ' ' + index]) index += 1;
        candidate = candidate + ' ' + index;
      }
      label = candidate;
    }
    used[label] = true;
    return label;
  }

  function typeForExtension(ext) {
    switch (ext) {
      case 'mp4':
      case 'm4v':
        return 'mp4';
      case 'webm':
        return 'webm';
      case 'mkv':
        return 'mkv';
      case 'mov':
        return 'mov';
      case 'ogv':
        return 'ogv';
      default:
        return undefined;
    }
  }

  function subtitlesFromMetadata(meta, identifier) {
    var out = [];
    ensureArray(meta && meta.files).forEach(function (file) {
      var name = textOf(file && file.name);
      if (!name) return;
      var lower = name.toLowerCase();
      var ext = lower.split('.').pop();
      if (SUBTITLE_EXTS.indexOf(ext) === -1) return;
      var lang = 'und';
      var match = /(?:^|[._-])([a-z]{2})(?:[-_][a-z]{2})?\.(?:srt|vtt|ass|ssa)$/i.exec(name);
      if (match && KNOWN_LANGUAGES.indexOf(match[1].toLowerCase()) !== -1) {
        lang = match[1].toLowerCase();
      }
      out.push({
        url: downloadURL(identifier, name),
        lang: lang,
        label: prettyFileName(name),
        format: ext
      });
    });
    return out.slice(0, 8);
  }

  function pageResult(query, filters, page, sort) {
    var currentPage = Math.max(1, parseInt(page, 10) || 1);
    var response = http.get(searchURL(query, filters, currentPage, sort), {
      headers: { 'Accept': 'application/json', 'User-Agent': UA },
      timeout: 30
    });
    if (response.status < 200 || response.status >= 300) {
      throw new Error('Archive.org a répondu HTTP ' + response.status + '.');
    }
    var data = JSON.parse(response.body);
    if (!data || !data.response) {
      throw new Error('Réponse de recherche Archive.org illisible.');
    }
    var docs = ensureArray(data.response.docs);
    var numFound = parseInt(data.response.numFound, 10) || 0;
    var anime = [];
    var seen = {};
    docs.forEach(function (doc) {
      var item = docToAnime(doc);
      if (item && !seen[item.url]) {
        seen[item.url] = true;
        anime.push(item);
      }
    });
    return {
      anime: anime,
      hasNextPage: currentPage * PAGE_SIZE < numFound && anime.length > 0
    };
  }

  registerExtension({
    id: 'openarchive',
    name: 'Open Toon Archive',
    version: '1.0.0',
    lang: 'en',
    baseUrl: BASE,
    supportsLatest: true,
    filters: [
      {
        id: 'collection',
        name: 'Collection',
        type: 'select',
        defaultValue: '',
        options: [
          { value: '', label: 'Toutes les collections' },
          { value: 'animationandcartoons', label: 'Animation & dessins animés' },
          { value: 'classic_cartoons', label: 'Dessins animés classiques' },
          { value: 'short_films', label: 'Courts-métrages' }
        ]
      },
      {
        id: 'decade',
        name: 'Décennie',
        type: 'select',
        defaultValue: '',
        options: [
          { value: '', label: 'Toutes les époques' },
          { value: '1920', label: 'Années 1920' },
          { value: '1930', label: 'Années 1930' },
          { value: '1940', label: 'Années 1940' },
          { value: '1950', label: 'Années 1950' },
          { value: '1960', label: 'Années 1960' },
          { value: '1970', label: 'Années 1970' },
          { value: '1980', label: 'Années 1980' }
        ]
      }
    ],

    popular: function (page) {
      return pageResult('', {}, page, 'downloads desc');
    },

    latest: function (page) {
      return pageResult('', {}, page, 'publicdate desc');
    },

    search: function (query, filters, page) {
      return pageResult(query, filters || {}, page, query ? null : 'downloads desc');
    },

    details: function (anime) {
      var identifier = identifierOf(anime && anime.url);
      if (!identifier) throw new Error('Identifiant Archive.org manquant.');
      var meta = fetchMetadata(identifier);
      var info = meta.metadata || {};
      var fallback = anime || {};
      var subjects = parseGenres(info.subject);
      var year = parseYear(info.year) || parseYear(info.date) || parseYear(info.publicdate) || fallback.year;
      return {
        url: identifier,
        title: textOf(info.title).trim() || fallback.title || identifier,
        thumbnail: thumbnailURL(identifier),
        banner: thumbnailURL(identifier),
        description: stripHtml(info.description) || stripHtml(fallback.description),
        genres: subjects.length ? subjects : (ensureArray(fallback.genres) || []),
        status: 'completed',
        studio: textOf(info.creator).trim() || fallback.studio || 'Internet Archive',
        year: year,
        alternativeTitles: ensureArray(info.alternative_title).map(textOf).filter(Boolean)
      };
    },

    episodes: function (anime) {
      var identifier = identifierOf(anime && anime.url);
      if (!identifier) throw new Error('Identifiant Archive.org manquant.');
      var meta = fetchMetadata(identifier);
      var info = meta.metadata || {};
      var groups = groupsFromMetadata(meta, identifier);
      if (!groups.length) {
        throw new Error('Aucune vidéo lisible trouvée dans « ' + identifier + ' ».');
      }
      var title = textOf(info.title).trim() || (anime && anime.title) || identifier;
      var upload = textOf(info.publicdate).trim() || textOf(info.date).trim() || undefined;
      return groups.map(function (group, index) {
        return {
          url: identifier + '#' + group.key,
          number: index + 1,
          title: groups.length > 1 ? prettyFileName(group.files[0].name) : title,
          dateUpload: upload,
          thumbnail: thumbnailURL(identifier),
          filler: false
        };
      });
    },

    videos: function (episode) {
      var ref = episodeRef(episode);
      if (!ref.identifier) throw new Error('Référence d\'épisode invalide.');
      var meta = fetchMetadata(ref.identifier);
      var groups = groupsFromMetadata(meta, ref.identifier);
      if (!groups.length) {
        throw new Error('Aucune source vidéo disponible pour cet épisode.');
      }
      var group = null;
      if (ref.key) {
        for (var i = 0; i < groups.length; i += 1) {
          if (groups[i].key === ref.key) {
            group = groups[i];
            break;
          }
        }
      }
      if (!group) {
        if (groups.length === 1) group = groups[0];
        else if (!ref.key) group = groups[0];
      }
      if (!group) {
        throw new Error('Cet épisode n\'est plus disponible dans l\'archive.');
      }
      var subtitles = subtitlesFromMetadata(meta, ref.identifier);
      var used = {};
      return group.files.slice(0, 8).map(function (file) {
        var source = {
          url: downloadURL(ref.identifier, file.name),
          quality: qualityFor(file, used),
          server: 'Internet Archive',
          headers: { 'Referer': BASE + '/', 'User-Agent': UA }
        };
        var type = typeForExtension(file.ext);
        if (type) source.type = type;
        if (subtitles.length) source.subtitles = subtitles;
        return source;
      });
    },

    recommendations: function (anime) {
      var identifier = identifierOf(anime && anime.url);
      var genres = ensureArray(anime && anime.genres).map(textOf).filter(Boolean);
      var title = textOf(anime && anime.title).trim();
      var term = genres.length ? genres[0] : (title.split(/\s+/)[0] || '');
      try {
        var page = pageResult(term, {}, 1, 'downloads desc');
        return page.anime.filter(function (item) { return item.url !== identifier; }).slice(0, 8);
      } catch (e) {
        return [];
      }
    }
  });
})();
