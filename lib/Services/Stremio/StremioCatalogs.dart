import 'dart:convert';

import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/DEpisode.dart';
import '../../Models/DMedia.dart';
import '../../Models/Pages.dart';
import 'StremioAddon.dart';

/// What to ask stream providers for: an episode or movie under every id it is
/// known by. Stored in [DEpisode.url].
class StremioVideo {
  StremioVideo(this.type, this.ids, {this.streams});

  factory StremioVideo.parse(String url) {
    final json = jsonDecode(url) as Map;
    return StremioVideo('${json['type']}', [
      for (final id in json['ids'] as List) '$id',
    ], streams: json['streams'] as List?);
  }

  final String type;
  final List<String> ids;

  /// Streams some add-ons put into the metadata itself.
  final List? streams;

  String get url => jsonEncode({'type': type, 'ids': ids, 'streams': ?streams});

  static final _imdb = RegExp(r'^(tt\d+)(?::(\d+):(\d+))?$');

  /// The IMDb title, season and episode, when known.
  ({String title, int? season, int? episode})? get imdb {
    for (final id in ids) {
      final match = _imdb.firstMatch(id);
      if (match == null) continue;
      return (
        title: match.group(1)!,
        season: int.tryParse(match.group(2) ?? ''),
        episode: int.tryParse(match.group(3) ?? ''),
      );
    }
    return null;
  }
}

/// The public catalogs that name titles and episodes for providers that only
/// have streams: Kitsu for anime, where every season is an entry of its own as
/// on AniList and MyAnimeList, and Cinemeta (IMDb) for everything.
class StremioCatalogs {
  StremioCatalogs._();

  static final kitsu = StremioAddon(
    'https://anime-kitsu.strem.fun/manifest.json',
    const {
      'name': 'Anime Kitsu',
      'resources': ['catalog', 'meta'],
      'types': ['anime', 'movie', 'series'],
      'idPrefixes': ['kitsu', 'mal', 'anilist', 'anidb'],
      'catalogs': [
        {
          'type': 'anime',
          'id': 'kitsu-anime-popular',
          'extra': [
            {'name': 'skip'},
          ],
        },
        {
          'type': 'anime',
          'id': 'kitsu-anime-airing',
          'extra': [
            {'name': 'skip'},
          ],
        },
        {
          'type': 'anime',
          'id': 'kitsu-anime-list',
          'extra': [
            {'name': 'search', 'isRequired': true},
          ],
        },
      ],
    },
  );

  static final cinemeta = StremioAddon(
    'https://v3-cinemeta.strem.io/manifest.json',
    const {
      'name': 'Cinemeta',
      'resources': ['catalog', 'meta'],
      'types': ['movie', 'series'],
      'idPrefixes': ['tt'],
      'catalogs': [
        {
          'type': 'series',
          'id': 'top',
          'extra': [
            {'name': 'search'},
            {'name': 'skip'},
          ],
        },
        {
          'type': 'movie',
          'id': 'top',
          'extra': [
            {'name': 'search'},
            {'name': 'skip'},
          ],
        },
      ],
    },
  );

  static const trackers = ['anilist', 'mal', 'kitsu', 'imdb'];

  static Future<Pages> popular(int page) =>
      browse(kitsu, [kitsu.catalogs[0]], page);

  static Future<Pages> latest(int page) =>
      browse(kitsu, [kitsu.catalogs[1]], page);

  static Future<Pages> search(String query) async => Pages(
    list: await _join([searchIn(kitsu, query), searchIn(cinemeta, query)]),
    hasNextPage: false,
  );

  static Future<Pages> byTracker(String tracker, String externalId) async {
    final id = tracker == 'imdb' ? externalId : '$tracker:$externalId';
    final found = await _metaOf(tracker == 'imdb' ? cinemeta : kitsu, id);
    return Pages(
      list: [if (found != null) mediaOf(found.meta, found.type)],
      hasNextPage: false,
    );
  }

  static Future<({String type, Map<String, dynamic> meta})?> _metaOf(
    StremioAddon addon,
    String id,
  ) async {
    for (final type in const ['series', 'movie']) {
      final meta = await _cached(addon, type, id).catchError((Object e) {
        if (type == 'movie') throw e;
        return null;
      });
      if (meta != null) return (type: '${meta['type'] ?? type}', meta: meta);
    }
    return null;
  }

  static final _metas = <String, (DateTime, Future<Map<String, dynamic>?>)>{};

  static Future<Map<String, dynamic>?> _cached(
    StremioAddon addon,
    String type,
    String id,
  ) {
    final now = DateTime.now();
    _metas.removeWhere((_, e) => now.difference(e.$1).inMinutes >= 15);
    final key = '${addon.manifestUrl}|$type|$id';
    final known = _metas[key];
    if (known != null) return known.$2;
    final load = addon.meta(type, id);
    _metas[key] = (now, load);
    load.then(
      (_) {},
      onError: (Object _) {
        _metas.remove(key);
      },
    );
    return load;
  }

  /// The metadata for [id] from the first of [addons] or the public catalogs
  /// that has it.
  static Future<Map<String, dynamic>?> meta(
    String type,
    String id, {
    Iterable<StremioAddon> addons = const [],
  }) async {
    Object? failure;
    for (final addon in {...addons, kitsu, cinemeta}) {
      if (!addon.serves('meta', type: type, id: id)) continue;
      try {
        final meta = await _cached(addon, type, id);
        if (meta != null) return meta;
      } catch (e) {
        Logger.log('${addon.name} has no details for $id: $e');
        failure ??= e;
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  /// TMDB's id for an IMDb title.
  static Future<String?> tmdbId(String imdbId, String type) async {
    final meta = await _cached(cinemeta, type, imdbId);
    final id = meta?['moviedb_id'];
    return id == null ? null : '$id';
  }

  static final _offsets = <String, int>{};

  /// A page of [catalogs]. Add-ons skip by item count, so where a page starts
  /// is known once the one before it has loaded.
  static Future<Pages> browse(
    StremioAddon addon,
    List<StremioCatalog> catalogs,
    int page,
  ) async {
    var more = false;
    Future<List<DMedia>> load(StremioCatalog catalog) async {
      final extra = catalog.browseExtra;
      final pages = catalog.supports('skip');
      if (extra == null || (page > 1 && !pages)) return const [];
      String key(int page) =>
          '${addon.manifestUrl}|${catalog.type}|${catalog.id}|$page';
      final skip = page == 1 ? 0 : _offsets[key(page)];
      if (skip == null) return const [];
      final metas = await addon.catalog(catalog, {
        ...extra,
        if (skip > 0) 'skip': '$skip',
      });
      if (pages && metas.isNotEmpty) {
        _offsets[key(page + 1)] = skip + metas.length;
        more = true;
      }
      return [for (final m in metas) mediaOf(m, catalog.type)];
    }

    final list = await _join([for (final c in catalogs) load(c)]);
    return Pages(list: list, hasNextPage: more);
  }

  /// What the search catalogs of [addon] find, titles that are exactly the
  /// [query] first: every type is a catalog of its own.
  static Future<List<DMedia>> searchIn(StremioAddon addon, String query) async {
    final found = await _join([
      for (final c in addon.catalogs.where((c) => c.supports('search')))
        addon
            .catalog(c, {'search': query})
            .then((metas) => [for (final m in metas) mediaOf(m, c.type)]),
    ]);
    final wanted = query.trim().toLowerCase();
    bool exact(DMedia media) => media.title?.toLowerCase() == wanted;
    return [...found.where(exact), ...found.where((m) => !exact(m))];
  }

  /// Alternates between the lists, which are each sorted by relevance. Fails
  /// only when all of them did.
  static Future<List<DMedia>> _join(List<Future<List<DMedia>>> loads) async {
    Object? failure;
    final lists = await Future.wait([
      for (final load in loads)
        load.catchError((Object e) {
          failure ??= e;
          return const <DMedia>[];
        }),
    ]);
    final seen = <String?>{};
    final longest = lists.fold(0, (n, l) => l.length > n ? l.length : n);
    final out = [
      for (var i = 0; i < longest; i++)
        for (final list in lists)
          if (i < list.length && seen.add(list[i].url)) list[i],
    ];
    if (out.isEmpty && failure != null) throw failure!;
    return out;
  }

  static DMedia mediaOf(Map<String, dynamic> meta, String type) => DMedia(
    title: '${meta['name'] ?? ''}',
    url: '${meta['type'] ?? type}/${meta['id']}',
    cover: meta['poster']?.toString(),
    description: meta['description']?.toString(),
    genre: _names(meta['genres'] ?? meta['genre']),
  );

  /// Splits the [DMedia.url] made by [mediaOf].
  static (String type, String id) parseUrl(String url) {
    final slash = url.indexOf('/');
    if (slash <= 0) throw FormatException('Not a Stremio title: $url');
    return (url.substring(0, slash), url.substring(slash + 1));
  }

  static List<String>? _names(Object? value) =>
      value is List ? [for (final e in value) '$e'] : null;

  /// [meta] with its episodes, newest first and grouped by season.
  static DMedia detailOf(Map<String, dynamic> meta, String fallbackType) {
    final type = '${meta['type'] ?? fallbackType}';
    final now = DateTime.now();
    final videos = <(num, num, DEpisode)>[];
    final raw = [
      for (final v in meta['videos'] as List? ?? const [])
        if (v is Map && v['id'] != null) v,
    ];
    final seasons = {for (final v in raw) v['season']};
    for (final (i, v) in raw.indexed) {
      final released = DateTime.tryParse('${v['released'] ?? ''}');
      if (released != null && released.isAfter(now)) continue;
      final season = v['season'] as num? ?? 0;
      final episode = (v['episode'] ?? v['number']) as num? ?? i + 1;
      final imdb = v['imdb_id'];
      videos.add((
        // Specials come after the seasons.
        season == 0 ? double.maxFinite : season,
        episode,
        DEpisode(
          url: StremioVideo(type, [
            '${v['id']}',
            if (imdb != null)
              type == 'movie'
                  ? '$imdb'
                  : '$imdb:${v['imdbSeason'] ?? season}:'
                        '${v['imdbEpisode'] ?? episode}',
          ], streams: v['streams'] as List?).url,
          name: '${v['title'] ?? v['name'] ?? ''}',
          episodeNumber: '$episode',
          scanlator: seasons.length < 2
              ? null
              : season == 0
              ? 'Specials'
              : 'Season $season',
          thumbnail: v['thumbnail']?.toString(),
          description: (v['overview'] ?? v['description'])?.toString(),
          dateUpload: released?.millisecondsSinceEpoch.toString(),
        ),
      ));
    }
    videos.sort((a, b) {
      final bySeason = b.$1.compareTo(a.$1);
      return bySeason != 0 ? bySeason : b.$2.compareTo(a.$2);
    });

    final media = mediaOf(meta, type);
    final hints = meta['behaviorHints'];
    media.episodes = raw.isNotEmpty
        ? [for (final v in videos) v.$3]
        : [
            DEpisode(
              url: StremioVideo(type, [
                '${(hints is Map ? hints['defaultVideoId'] : null) ?? meta['id']}',
              ]).url,
              name: media.title,
              episodeNumber: '1',
            ),
          ];
    return media;
  }
}

/// Browsing and details for a source that only has streams.
mixin PublicCatalogSource on SourceMethods {
  @override
  Future<Pages> getPopular(int page) => StremioCatalogs.popular(page);

  @override
  Future<Pages> getLatestUpdates(int page) => StremioCatalogs.latest(page);

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters) async =>
      page > 1
      ? Pages(list: [], hasNextPage: false)
      : StremioCatalogs.search(query);

  @override
  Future<List<String>> getSupportedTrackers() async => StremioCatalogs.trackers;

  @override
  Future<Pages> searchByTracker(
    String tracker,
    String externalId, {
    int page = 1,
  }) => StremioCatalogs.byTracker(tracker, externalId);

  @override
  Future<DMedia> getDetail(DMedia media) async {
    final (type, id) = StremioCatalogs.parseUrl(media.url ?? '');
    final meta = await StremioCatalogs.meta(type, id);
    if (meta == null) throw Exception('No details were found for this title');
    return StremioCatalogs.detailOf(meta, type);
  }
}
