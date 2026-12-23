import 'dart:convert';

import 'package:dartotsu_extension_bridge/Engines/TorrentEngine/TorrentLink.dart';
import 'package:dartotsu_extension_bridge/Extensions/RepoGuard.dart';
import 'package:dartotsu_extension_bridge/Models/Source.dart';
import 'package:dartotsu_extension_bridge/Services/Nuvio/Models/Source.dart';
import 'package:dartotsu_extension_bridge/Services/Nuvio/NuvioExtensions.dart';
import 'package:dartotsu_extension_bridge/Services/Nuvio/NuvioSourceMethods.dart';
import 'package:dartotsu_extension_bridge/Services/Seanime/Models/Source.dart';
import 'package:dartotsu_extension_bridge/Services/Seanime/SeanimeExtensions.dart';
import 'package:dartotsu_extension_bridge/Services/Seanime/SeanimeTorrentMethods.dart';
import 'package:dartotsu_extension_bridge/Services/Stremio/Models/Source.dart';
import 'package:dartotsu_extension_bridge/Services/Stremio/StremioAddon.dart';
import 'package:dartotsu_extension_bridge/Services/Stremio/StremioCatalogs.dart';
import 'package:dartotsu_extension_bridge/Services/Stremio/StremioExtensions.dart';
import 'package:dartotsu_extension_bridge/Services/Stremio/StremioSourceMethods.dart';
import 'package:flutter_test/flutter_test.dart';

RepoFormat? formatOf(Object json) =>
    detectRepoFormat(utf8.encode(jsonEncode(json)));

void main() {
  test('Stremio links lead to the manifest', () {
    const manifest = 'https://a.test/x/manifest.json';
    for (final link in [
      manifest,
      'stremio://a.test/x/manifest.json',
      ' https://a.test/x/ ',
      'https://a.test/x/configure',
    ]) {
      expect(stremioManifestUrl(link), manifest);
    }
    expect(
      stremioManifestUrl('https://api.strem.io/addonscollection.json'),
      'https://api.strem.io/addonscollection.json',
    );
    expect(
      stremioManifestUrl('https://a.test/manifest.json?key=1'),
      'https://a.test/manifest.json?key=1',
    );
  });

  final manifest = {
    'id': 'org.test',
    'version': '1.2.0',
    'name': 'Test',
    'types': ['movie', 'series'],
    'idPrefixes': ['tt'],
    'resources': [
      'catalog',
      {
        'name': 'stream',
        'types': ['movie'],
        'idPrefixes': ['tt', 'kitsu'],
      },
    ],
    'catalogs': [
      {
        'type': 'movie',
        'id': 'top',
        'extra': [
          {'name': 'skip'},
        ],
      },
      {
        'type': 'movie',
        'id': 'year',
        'extra': [
          {
            'name': 'genre',
            'isRequired': true,
            'options': ['2026', '2025'],
          },
        ],
      },
      {
        'type': 'movie',
        'id': 'find',
        'extra': [
          {'name': 'search', 'isRequired': true},
        ],
      },
    ],
  };

  test('Stremio repositories are a manifest or a collection', () {
    const url = 'https://a.test/manifest.json';
    final single = parseStremioRepo((
      jsonEncode(manifest),
      url,
      ItemType.anime,
    ));
    expect(single.single.id, 'org.test@$url');
    expect(single.single.version, '1.2.0');

    final collection = jsonEncode([
      {'transportUrl': url, 'manifest': manifest},
      {'transportUrl': 'http://127.0.0.1:11470/manifest.json', 'manifest': {}},
    ]);
    final listed = parseStremioRepo((
      collection,
      'https://a.test/all.json',
      ItemType.anime,
    ));
    expect(listed.single.repo, 'https://a.test/all.json');
    expect((listed.single as StremioSource).addon.baseUrl, 'https://a.test');
    expect(parseStremioRepo((collection, url, ItemType.manga)), isEmpty);

    final copy = StremioSource.fromJson(
      jsonDecode(jsonEncode(single.single.toJson())),
    );
    expect(copy.addon.name, 'Test');
  });

  test('Stremio add-ons answer for the types and ids they declare', () {
    final addon = StremioAddon('https://a.test/manifest.json', manifest);
    expect(addon.serves('stream', type: 'movie', id: 'kitsu:1'), isTrue);
    expect(addon.serves('stream', type: 'series', id: 'tt1'), isFalse);
    expect(addon.serves('catalog', type: 'series', id: 'tt1'), isTrue);
    expect(addon.serves('subtitles'), isFalse);
    expect(addon.catalogs[0].browseExtra, isEmpty);
    expect(addon.catalogs[1].browseExtra, {'genre': '2026'});
    expect(addon.catalogs[2].browseExtra, isNull);
  });

  test('Stremio details list the newest episode first, specials apart', () {
    final media = StremioCatalogs.detailOf({
      'id': 'tt1',
      'type': 'series',
      'name': 'Show',
      'videos': [
        {'id': 'tt1:0:1', 'season': 0, 'episode': 1, 'title': 'Extra'},
        {'id': 'tt1:1:1', 'season': 1, 'episode': 1, 'title': 'One'},
        {'id': 'tt1:1:2', 'season': 1, 'episode': 2, 'title': 'Two'},
        {
          'id': 'tt1:1:3',
          'season': 1,
          'episode': 3,
          'released': '2999-01-01T00:00:00.000Z',
        },
      ],
    }, 'series');
    expect(
      [for (final e in media.episodes!) (e.scanlator, e.episodeNumber)],
      [('Specials', '1'), ('Season 1', '2'), ('Season 1', '1')],
    );
  });

  test('Kitsu episodes keep the season they have on IMDb', () {
    final media = StremioCatalogs.detailOf({
      'id': 'kitsu:49240',
      'type': 'series',
      'name': 'Show 2nd Season',
      'videos': [
        {
          'id': 'kitsu:49240:1',
          'season': 1,
          'episode': 1,
          'imdb_id': 'tt22248376',
          'imdbSeason': 2,
          'imdbEpisode': 1,
        },
      ],
    }, 'series');
    final video = StremioVideo.parse(media.episodes!.single.url!);
    expect(video.ids, ['kitsu:49240:1', 'tt22248376:2:1']);
    expect(video.imdb, (title: 'tt22248376', season: 2, episode: 1));
  });

  test('Movies have one episode', () {
    final media = StremioCatalogs.detailOf({
      'id': 'tt5',
      'type': 'movie',
      'name': 'Film',
    }, 'movie');
    final video = StremioVideo.parse(media.episodes!.single.url!);
    expect(video.type, 'movie');
    expect(video.imdb?.title, 'tt5');
    expect(video.imdb?.season, isNull);
  });

  test('Torrent streams name the wanted file', () {
    final video = stremioVideo(
      {
        'name': 'Torrentio\n4k',
        'title': 'Show S01E03 & more.mkv\n👤 12',
        'infoHash': 'abc',
        'fileIdx': 3,
        'sources': ['tracker:udp://t.test:80', 'dht:abc'],
        'behaviorHints': {'filename': 'Show S01E03 & more.mkv'},
      },
      'Torrentio',
      3,
      const [],
    )!;
    expect(video.quality, 'Torrentio 4k');
    final link = TorrentLink.parse(video.url);
    expect(link.file, 'Show S01E03 & more.mkv');
    expect(link.episode, 3);
    expect(
      link.url,
      'magnet:?xt=urn:btih:abc&dn=Show%20S01E03%20%26%20more.mkv'
      '&tr=udp%3A%2F%2Ft.test%3A80',
    );
    expect(TorrentLink.parse('https://a.test/x').url, 'https://a.test/x');
  });

  test('Streams that open elsewhere are left out', () {
    expect(
      stremioVideo({'externalUrl': 'https://x'}, 'A', 1, const []),
      isNull,
    );
  });

  test('Nuvio repositories list the scrapers for this platform', () {
    const url = 'https://a.test/repo/main/manifest.json';
    final sources = parseNuvioRepo((
      jsonEncode({
        'name': 'Repo',
        'scrapers': [
          {
            'id': 'one',
            'name': 'One',
            'version': '1.0.1',
            'filename': 'providers/one.js',
            'supportedTypes': ['movie', 'tv'],
            'contentLanguage': ['en'],
            'enabled': true,
          },
          {'id': 'off', 'filename': 'providers/off.js', 'enabled': false},
          {
            'id': 'not-here',
            'filename': 'providers/x.js',
            'disabledPlatforms': [
              'android',
              'ios',
              'linux',
              'macos',
              'windows',
            ],
          },
        ],
      }),
      url,
      ItemType.anime,
    ));
    final source = sources.single as NuvioSource;
    expect(source.sourceCodeUrl, 'https://a.test/repo/main/providers/one.js');
    expect(source.lang, 'en');
    expect(source.types, ['movie', 'tv']);
    final copy = NuvioSource.fromJson(
      jsonDecode(jsonEncode((source..sourceCode = 'x').toJson())),
    );
    expect((copy.pluginId, copy.sourceCode), ('one', 'x'));
  });

  test('Seanime marketplaces are split into anime and manga', () {
    final body = jsonEncode([
      for (final type in [
        'onlinestream-provider',
        'anime-torrent-provider',
        'manga-provider',
        'plugin',
      ])
        {
          'id': type,
          'name': type,
          'type': type,
          'lang': 'multi',
          'language': 'typescript',
          'manifestURI': 'https://a.test/$type.json',
          'payloadURI': '',
        },
    ]);
    List<SeanimeKind> kinds(ItemType type) => [
      for (final s in parseSeanimeRepo((body, 'https://a.test/m.json', type)))
        (s as SeanimeSource).kind,
    ];
    expect(kinds(ItemType.anime), [SeanimeKind.stream, SeanimeKind.torrent]);
    expect(kinds(ItemType.manga), [SeanimeKind.manga]);
    expect(kinds(ItemType.novel), isEmpty);

    final single = parseSeanimeRepo((
      jsonEncode({'id': 'x', 'type': 'manga-provider', 'payload': 'code'}),
      'https://a.test/x.json',
      ItemType.manga,
    ));
    expect(
      (single.single as SeanimeSource).manifestUrl,
      'https://a.test/x.json',
    );
    final copy = SeanimeSource.fromJson(
      jsonDecode(jsonEncode(single.single.toJson())),
    );
    expect(copy.kind, SeanimeKind.manga);
  });

  test('Torrents of the wanted season come first', () {
    List<Object?> sorted(String title) => [
      for (final t in SeanimeTorrentMethods.sortTorrents([
        {'name': '[A] Show S2 - 03 (1080p)', 'seeders': 400},
        {'name': '[B] Show - 03 (1080p)', 'seeders': 100},
        {'name': 'Show.S01E03.1080p', 'seeders': '150'},
        {'name': '[C] Show 2nd Season 03', 'seeders': 20},
      ], title))
        t['seeders'],
    ];
    expect(sorted('Show'), ['150', 100, 400, 20]);
    expect(sorted('Show 2nd Season'), [400, 100, 20, '150']);
  });

  test('Repository formats are told apart', () {
    expect(formatOf(manifest), RepoFormat.stremio);
    expect(
      formatOf([
        {'transportUrl': 'https://a', 'manifest': manifest},
      ]),
      RepoFormat.stremio,
    );
    expect(formatOf({'name': 'x', 'scrapers': []}), RepoFormat.nuvio);
    expect(
      formatOf([
        {'id': 'x', 'type': 'plugin', 'manifestURI': 'https://a'},
      ]),
      RepoFormat.seanime,
    );
    expect(
      formatOf([
        {'pkg': 'eu.x', 'apk': 'x.apk'},
      ]),
      RepoFormat.tachiyomi,
    );
  });

  test('Plugin settings become preferences', () {
    final list = pluginPreference({
      'key': 'server',
      'type': 'select',
      'label': 'Server',
      'options': [
        {'label': 'A', 'value': 'a'},
        {'label': 'B', 'value': 'b'},
      ],
    }, 'b')!;
    expect(list.listPreference!.entries, ['A', 'B']);
    expect(list.listPreference!.valueIndex, 1);
    expect(
      pluginPreference({
        'key': 'on',
        'type': 'toggle',
      }, 'true')!.switchPreferenceCompat!.value,
      isTrue,
    );
    expect(
      pluginPreference({
        'key': 't',
        'type': 'text',
      }, null)!.editTextPreference!.value,
      '',
    );
    expect(pluginPreference({'key': 'h', 'type': 'header'}, null), isNull);
  });
}
