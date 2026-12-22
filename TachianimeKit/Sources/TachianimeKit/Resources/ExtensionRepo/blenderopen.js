/*
 * Tachianime demo extension — Blender Open Movies
 * Curated catalog of open animated films with verified public playback sources
 * (MP4, MOV, MKV, WebM and one HLS demo stream).
 */
(function () {
  'use strict';

  var PAGE_SIZE = 6;
  var ARCHIVE_REFERER = 'https://archive.org/';
  var ARCHIVE_IMG = 'https://archive.org/services/img/';

  function archiveSources(identifier, files) {
    return files.map(function (file) {
      return {
        url: 'https://archive.org/download/' + encodeURIComponent(identifier) + '/' + file.path,
        quality: file.quality,
        server: file.server || 'Internet Archive',
        type: file.type,
        archive: true
      };
    });
  }

  var CATALOG = [
    {
      id: 'ElephantsDream',
      title: 'Elephants Dream',
      year: 2006,
      studio: 'Blender Foundation',
      genres: ['Animation', 'Expérimental', 'Science-fiction'],
      description: 'Deux voyageurs, Proog et Emo, parcourent un monde mécanique étrange et mouvant. Un court-métrage onirique sur l\'imagination, la technologie et la façon dont on perçoit la réalité.',
      thumbnail: ARCHIVE_IMG + 'ElephantsDream',
      episodes: [
        {
          key: 'film',
          title: 'Elephants Dream',
          sources: archiveSources('ElephantsDream', [
            { path: 'ed_hd.mp4', quality: '360p', type: 'mp4' },
            { path: 'ed_1024_512kb.mp4', quality: '240p', type: 'mp4' }
          ])
        }
      ]
    },
    {
      id: 'Sintel',
      title: 'Sintel',
      year: 2010,
      studio: 'Blender Foundation',
      genres: ['Animation', 'Fantasy', 'Aventure'],
      description: 'Sintel, une jeune femme solitaire, traverse des terres hostiles à la recherche du dragonneau qu\'elle a sauvé et perdu. Une quête de fantasy poignante portée par un univers visuel saisissant.',
      thumbnail: ARCHIVE_IMG + 'Sintel',
      episodes: [
        {
          key: 'film',
          title: 'Sintel',
          sources: archiveSources('Sintel', [
            { path: 'sintel-2048-stereo.mp4', quality: '872p stéréo', type: 'mp4' },
            { path: 'sintel-2048-surround.mp4', quality: '872p surround', type: 'mp4' },
            { path: 'sintel-2048-stereo_512kb.mp4', quality: '240p', type: 'mp4' }
          ])
        },
        {
          key: 'trailer',
          title: 'Bande-annonce',
          sources: [
            {
              url: 'https://download.blender.org/durian/trailer/sintel_trailer-1080p.mp4',
              quality: '1080p',
              server: 'Blender Foundation',
              type: 'mp4'
            },
            {
              url: 'https://download.blender.org/durian/trailer/sintel_trailer-720p.mp4',
              quality: '720p',
              server: 'Blender Foundation',
              type: 'mp4'
            }
          ]
        }
      ]
    },
    {
      id: 'Tears-of-Steel',
      title: 'Tears of Steel',
      year: 2012,
      studio: 'Blender Foundation',
      genres: ['Science-fiction', 'Action', 'Animation'],
      description: 'Dans un Amsterdam futuriste ravagé par une guerre contre des robots, un groupe de scientifiques tente de réécrire le passé grâce à une technologie de réalité augmentée.',
      thumbnail: ARCHIVE_IMG + 'Tears-of-Steel',
      episodes: [
        {
          key: 'film',
          title: 'Tears of Steel',
          sources: archiveSources('Tears-of-Steel', [
            { path: 'tears_of_steel_1080p.mkv', quality: '1080p MKV', type: 'mkv' },
            { path: 'tears_of_steel_1080p.webm', quality: '1080p WebM', type: 'webm' },
            { path: 'tears_of_steel_720p.mov', quality: '720p MOV', type: 'mov' },
            { path: 'tears_of_steel_720p.mp4', quality: '360p MP4', type: 'mp4' }
          ])
        }
      ]
    },
    {
      id: 'BigBuckBunny_124',
      title: 'Big Buck Bunny',
      year: 2008,
      studio: 'Blender Foundation',
      genres: ['Animation', 'Comédie', 'Famille'],
      description: 'Un lapin géant au grand cœur subit les moqueries de trois rongeurs. Sa vengeance, pleine d\'humour et de douceur, mêle animation colorée et gags visuels.',
      thumbnail: ARCHIVE_IMG + 'BigBuckBunny_124',
      episodes: [
        {
          key: 'film',
          title: 'Big Buck Bunny',
          sources: [
            {
              url: 'https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8',
              quality: 'Auto (HLS)',
              server: 'Flux HLS de démonstration',
              type: 'hls'
            }
          ].concat(archiveSources('BigBuckBunny_124', [
            { path: 'Content/big_buck_bunny_720p_surround.mp4', quality: '720p MP4', type: 'mp4' }
          ])).concat(archiveSources('BigBuckBunny', [
            { path: 'big_buck_bunny_480p_h264.mov', quality: '480p MOV', type: 'mov' }
          ]))
        }
      ]
    },
    {
      id: 'CosmosLaundromatFirstCycle',
      title: 'Cosmos Laundromat : First Cycle',
      year: 2015,
      studio: 'Blender Foundation',
      genres: ['Animation', 'Drame', 'Fantasy'],
      description: 'Sur une île déserte, un mouton suicidaire rencontre un marchand mystérieux qui lui propose une vie meilleure. Le premier cycle d\'une fable philosophique et surréaliste.',
      thumbnail: ARCHIVE_IMG + 'CosmosLaundromatFirstCycle',
      episodes: [
        {
          key: 'film',
          title: 'Cosmos Laundromat : First Cycle',
          sources: archiveSources('CosmosLaundromatFirstCycle', [
            { path: 'Cosmos%20Laundromat%20-%20First%20Cycle%20(1080p).mp4', quality: '1080p', type: 'mp4' }
          ]).concat(archiveSources('cosmos-laundromat', [
            { path: 'Cosmos%20Laundromat.mp4', quality: '320p', server: 'Internet Archive (copie légère)', type: 'mp4' }
          ]))
        }
      ]
    },
    {
      id: 'spring_blenderopenmovie',
      title: 'Spring',
      year: 2019,
      studio: 'Blender Animation Studio',
      genres: ['Animation', 'Fantasy', 'Famille'],
      description: 'Une jeune bergère et son chien luttent contre l\'hiver pour permettre à la nature de renaître. Un conte poétique sur le cycle des saisons.',
      thumbnail: ARCHIVE_IMG + 'spring_blenderopenmovie',
      episodes: [
        {
          key: 'film',
          title: 'Spring',
          sources: archiveSources('spring_blenderopenmovie', [
            { path: 'Spring%20-%20Blender%20Open%20Movie%20-%20YouTube.mkv', quality: '858p MKV', type: 'mkv' },
            { path: 'Spring%20-%20Blender%20Open%20Movie%20-%20YouTube.mp4', quality: '480p MP4', type: 'mp4' }
          ]).concat(archiveSources('springopenmovie', [
            { path: 'springopenmovie.mp4', quality: '804p MP4', server: 'Internet Archive (copie 2)', type: 'mp4' }
          ]))
        }
      ]
    },
    {
      id: 'charge-blender-open-movie-1608p',
      title: 'Charge',
      year: 2022,
      studio: 'Blender Studio',
      genres: ['Animation', 'Science-fiction', 'Action'],
      description: 'Dans un monde en ruines, une résistante et son robot affrontent une armée de machines pour préserver la vie. Un film d\'action animé à l\'esthétique spectaculaire.',
      thumbnail: ARCHIVE_IMG + 'charge-blender-open-movie-1608p',
      episodes: [
        {
          key: 'film',
          title: 'Charge',
          sources: archiveSources('charge-blender-open-movie-1608p', [
            { path: 'Charge%20-%20Blender%20Open%20Movie%201608p.mp4', quality: '1608p', type: 'mp4' }
          ])
        }
      ]
    },
    {
      id: 'coffee-run',
      title: 'Coffee Run',
      year: 2020,
      studio: 'Blender Animation Studio',
      genres: ['Animation', 'Comédie'],
      description: 'Après une course-poursuite endiablée à travers la ville, une femme trouve refuge dans un café et se remémore son passé. Un court-métrage énergique et plein d\'émotion.',
      thumbnail: ARCHIVE_IMG + 'coffee-run',
      episodes: [
        {
          key: 'film',
          title: 'Coffee Run',
          sources: archiveSources('coffee-run', [
            { path: 'Coffee%20Run.mp4', quality: '536p', type: 'mp4' }
          ])
        }
      ]
    }
  ];

  function normalize(value) {
    var s = String(value === null || value === undefined ? '' : value).toLowerCase();
    try {
      s = s.normalize('NFD').replace(/[\u0300-\u036f]/g, '');
    } catch (e) {
      s = s.replace(/[àâä]/g, 'a').replace(/[éèêë]/g, 'e').replace(/[îï]/g, 'i').replace(/[ôö]/g, 'o').replace(/[ùûü]/g, 'u').replace(/ç/g, 'c');
    }
    return s;
  }

  function toAnime(item) {
    return {
      url: item.id,
      title: item.title,
      thumbnail: item.thumbnail,
      banner: item.thumbnail,
      description: item.description,
      genres: item.genres.slice(),
      status: 'completed',
      studio: item.studio,
      year: item.year,
      alternativeTitles: []
    };
  }

  function findItem(value) {
    var id = String(value || '').trim();
    var hash = id.indexOf('#');
    if (hash !== -1) id = id.slice(0, hash);
    for (var i = 0; i < CATALOG.length; i += 1) {
      if (CATALOG[i].id === id) return CATALOG[i];
    }
    return null;
  }

  function matchesFormat(item, format) {
    if (!format) return true;
    return item.episodes.some(function (episode) {
      return episode.sources.some(function (source) {
        if (format === 'hls') return source.type === 'hls';
        if (format === 'mp4') return source.type === 'mp4' || source.type === 'mov';
        if (format === 'mkv') return source.type === 'mkv' || source.type === 'webm';
        return source.type === format;
      });
    });
  }

  function filterCatalog(filters) {
    filters = filters || {};
    var genre = filters.genre ? normalize(filters.genre) : '';
    var format = filters.format ? String(filters.format).toLowerCase() : '';
    return CATALOG.filter(function (item) {
      if (genre) {
        var hasGenre = item.genres.some(function (entry) { return normalize(entry) === genre; });
        if (!hasGenre) return false;
      }
      return matchesFormat(item, format);
    });
  }

  function pageResult(items, page) {
    var currentPage = Math.max(1, parseInt(page, 10) || 1);
    var start = (currentPage - 1) * PAGE_SIZE;
    var slice = items.slice(start, start + PAGE_SIZE);
    return {
      anime: slice.map(toAnime),
      hasNextPage: start + PAGE_SIZE < items.length
    };
  }

  registerExtension({
    id: 'blenderopen',
    name: 'Blender Open Movies',
    version: '1.0.0',
    lang: 'en',
    baseUrl: 'https://archive.org',
    supportsLatest: true,
    filters: [
      {
        id: 'genre',
        name: 'Genre',
        type: 'select',
        defaultValue: '',
        options: [
          { value: '', label: 'Tous les genres' },
          { value: 'Animation', label: 'Animation' },
          { value: 'Science-fiction', label: 'Science-fiction' },
          { value: 'Fantasy', label: 'Fantasy' },
          { value: 'Comédie', label: 'Comédie' },
          { value: 'Action', label: 'Action' },
          { value: 'Expérimental', label: 'Expérimental' }
        ]
      },
      {
        id: 'format',
        name: 'Format',
        type: 'select',
        defaultValue: '',
        options: [
          { value: '', label: 'Tous les formats' },
          { value: 'hls', label: 'HLS (streaming)' },
          { value: 'mp4', label: 'MP4 / MOV' },
          { value: 'mkv', label: 'MKV / WebM' }
        ]
      }
    ],

    popular: function (page) {
      return pageResult(filterCatalog({}), page);
    },

    latest: function (page) {
      var items = filterCatalog({}).slice().sort(function (a, b) { return b.year - a.year; });
      return pageResult(items, page);
    },

    search: function (query, filters, page) {
      var items = filterCatalog(filters || {});
      var tokens = normalize(query).split(/\s+/).filter(Boolean);
      if (tokens.length) {
        items = items.filter(function (item) {
          var haystack = normalize([
            item.title,
            item.description,
            item.studio,
            item.genres.join(' '),
            String(item.year)
          ].join(' '));
          return tokens.every(function (token) { return haystack.indexOf(token) !== -1; });
        });
      }
      return pageResult(items, page);
    },

    details: function (anime) {
      var item = findItem(anime && anime.url);
      if (!item) throw new Error('Film introuvable dans le catalogue.');
      return toAnime(item);
    },

    episodes: function (anime) {
      var item = findItem(anime && anime.url);
      if (!item) throw new Error('Film introuvable dans le catalogue.');
      return item.episodes.map(function (episode, index) {
        return {
          url: item.id + '#' + episode.key,
          number: index + 1,
          title: episode.title,
          dateUpload: item.year + '-01-01',
          thumbnail: item.thumbnail,
          filler: false
        };
      });
    },

    videos: function (episode) {
      var raw = String((episode && episode.url) || '').trim();
      var hash = raw.indexOf('#');
      var id = hash === -1 ? raw : raw.slice(0, hash);
      var key = hash === -1 ? 'film' : raw.slice(hash + 1);
      var item = findItem(id);
      if (!item) throw new Error('Film introuvable dans le catalogue.');
      var selected = null;
      for (var i = 0; i < item.episodes.length; i += 1) {
        if (item.episodes[i].key === key) {
          selected = item.episodes[i];
          break;
        }
      }
      if (!selected) selected = item.episodes[0];
      if (!selected || !selected.sources.length) {
        throw new Error('Aucune source vidéo disponible pour cet épisode.');
      }
      return selected.sources.map(function (source) {
        var out = {
          url: source.url,
          quality: source.quality,
          server: source.server,
          type: source.type
        };
        if (source.archive || source.url.indexOf('archive.org') !== -1) {
          out.headers = { 'Referer': ARCHIVE_REFERER };
        }
        return out;
      });
    },

    recommendations: function (anime) {
      var current = findItem(anime && anime.url);
      var currentGenres = current ? current.genres.map(normalize) : [];
      return CATALOG
        .filter(function (item) { return !current || item.id !== current.id; })
        .slice()
        .sort(function (a, b) {
          var scoreA = a.genres.filter(function (g) { return currentGenres.indexOf(normalize(g)) !== -1; }).length;
          var scoreB = b.genres.filter(function (g) { return currentGenres.indexOf(normalize(g)) !== -1; }).length;
          if (scoreA !== scoreB) return scoreB - scoreA;
          return Math.abs(a.year - (current ? current.year : a.year)) - Math.abs(b.year - (current ? current.year : b.year));
        })
        .slice(0, 6)
        .map(toAnime);
    }
  });
})();
