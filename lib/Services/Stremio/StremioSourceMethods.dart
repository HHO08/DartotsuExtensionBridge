import 'dart:async';

import '../../Engines/TorrentEngine/TorrentLink.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/DEpisode.dart';
import '../../Models/DMedia.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/SourceFilter.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import 'Models/Source.dart';
import 'StremioAddon.dart';
import 'StremioCatalogs.dart';

/// An add-on as a source. Add-ons are made to be combined, so what one lacks
/// comes from elsewhere: titles from the public catalogs ([StremioCatalogs]),
/// streams and subtitles from the other installed add-ons.
class StremioSourceMethods extends SourceMethods with PublicCatalogSource {
  StremioSourceMethods(this.source, this._installed);

  @override
  final StremioSource source;

  final List<StremioAddon> Function() _installed;

  late final StremioAddon _addon = source.addon;

  late final List<StremioCatalog> _browsable = [
    for (final c in _addon.catalogs)
      if (c.browseExtra != null) c,
  ];

  @override
  Future<List<SourceFilter>> getFilterList() async => [
    if (_browsable.length > 1)
      SourceFilter(
        type: 'select',
        name: 'Catalog',
        selectIndex: 0,
        selectOptions: [
          'All',
          for (final c in _browsable) '${c.name} (${c.type})',
        ],
      ),
  ];

  /// The first catalog of each type.
  @override
  Future<Pages> getPopular(int page) {
    if (_browsable.isEmpty) return super.getPopular(page);
    final byType = <String, StremioCatalog>{};
    for (final c in _browsable) {
      byType.putIfAbsent(c.type, () => c);
    }
    return StremioCatalogs.browse(_addon, byType.values.toList(), page);
  }

  static final _recent = RegExp(
    r'new|latest|recent|airing|updated|season',
    caseSensitive: false,
  );

  @override
  Future<Pages> getLatestUpdates(int page) {
    if (_browsable.isEmpty) return super.getLatestUpdates(page);
    final recent = [
      for (final c in _browsable)
        if (_recent.hasMatch('${c.id} ${c.name}')) c,
    ];
    return recent.isEmpty
        ? getPopular(page)
        : StremioCatalogs.browse(_addon, recent.take(3).toList(), page);
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters) async {
    if (query.trim().isEmpty) {
      final picked = switch (filters.firstOrNull) {
        {'selectIndex': final int index}
            when index > 0 && index <= _browsable.length =>
          _browsable[index - 1],
        _ => null,
      };
      return picked == null
          ? getPopular(page)
          : StremioCatalogs.browse(_addon, [picked], page);
    }
    if (!_addon.catalogs.any((c) => c.supports('search'))) {
      return super.search(query, page, filters);
    }
    return Pages(
      list: page > 1 ? [] : await StremioCatalogs.searchIn(_addon, query),
      hasNextPage: false,
    );
  }

  /// Ids are only looked up for an add-on that knows the public catalogs' ones.
  @override
  Future<List<String>> getSupportedTrackers() async {
    final resource = _addon.serves('stream')
        ? 'stream'
        : _addon.serves('meta')
        ? 'meta'
        : null;
    if (resource == null) return super.getSupportedTrackers();
    final imdb = _addon.serves(resource, id: 'tt1');
    final kitsu = _addon.serves(resource, id: 'kitsu:1');
    return imdb || kitsu ? super.getSupportedTrackers() : const [];
  }

  @override
  Future<DMedia> getDetail(DMedia media) async {
    final (type, id) = StremioCatalogs.parseUrl(media.url ?? '');
    final meta = await StremioCatalogs.meta(
      type,
      id,
      addons: [_addon, ..._installed()],
    );
    if (meta == null) throw Exception('No add-on has details for this title');
    return StremioCatalogs.detailOf(meta, type);
  }

  /// The id of [video] that [addon] takes for [resource].
  static String? _idFor(
    StremioAddon addon,
    String resource,
    StremioVideo video,
  ) {
    for (final id in video.ids) {
      if (addon.serves(resource, type: video.type, id: id)) return id;
    }
    return null;
  }

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async => [
    for (final batch in await getVideoStream(episode).toList()) ...batch,
  ];

  /// The add-on's streams. One without any, like a catalog, gets those of
  /// every installed add-on, as in Stremio.
  @override
  Stream<List<Video>> getVideoStream(DEpisode episode) async* {
    final video = StremioVideo.parse(episode.url ?? '');
    final number = num.tryParse(episode.episodeNumber);
    final installed = _installed();
    final subtitles = _subtitles(video, installed);

    final ready = [
      if (video.streams != null)
        ..._videos(video.streams!, _addon.name, number, const []),
    ];
    if (ready.isNotEmpty) yield ready;

    final providers = _addon.serves('stream') ? [_addon] : installed;
    final batches = StreamController<List<Video>>();
    Object? failure;
    var found = ready.isNotEmpty;
    unawaited(
      Future.wait([
        for (final addon in providers)
          if (_idFor(addon, 'stream', video) case final id?)
            () async {
              try {
                final streams = await addon.streams(video.type, id);
                final list = _videos(
                  streams,
                  addon.name,
                  number,
                  await subtitles,
                );
                if (list.isNotEmpty) batches.add(list);
              } catch (e) {
                Logger.log('${addon.name} has no streams for $id: $e');
                failure ??= e;
              }
            }(),
      ]).whenComplete(batches.close),
    );
    await for (final batch in batches.stream) {
      found = true;
      yield batch;
    }
    if (!found && failure != null) throw failure!;
  }

  static Future<List<Track>> _subtitles(
    StremioVideo video,
    List<StremioAddon> addons,
  ) async {
    final lists = await Future.wait([
      for (final addon in addons)
        if (_idFor(addon, 'subtitles', video) case final id?)
          addon
              .subtitles(video.type, id)
              .timeout(const Duration(seconds: 6))
              .catchError((Object e) {
                Logger.log('${addon.name} has no subtitles for $id: $e');
                return const <Map<String, dynamic>>[];
              }),
    ]);
    return _tracks([for (final list in lists) ...list]);
  }

  /// Several subtitles in one language are numbered to tell them apart.
  static List<Track> _tracks(Iterable<Object?> subtitles) {
    final counts = <String, int>{};
    return [
      for (final s in subtitles)
        if (s case {'url': final String url})
          Track(
            file: url,
            label: () {
              final lang = '${s['lang'] ?? s['id'] ?? 'Unknown'}';
              final n = counts[lang] = (counts[lang] ?? 0) + 1;
              return n == 1 ? lang : '$lang $n';
            }(),
          ),
    ];
  }

  static List<Video> _videos(
    List streams,
    String hoster,
    num? episode,
    List<Track> subtitles,
  ) => [
    for (final stream in streams)
      if (stream is Map) ?stremioVideo(stream, hoster, episode, subtitles),
  ];

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) async => const [];

  @override
  Future<String?> getNovelContent(DEpisode episode) async => null;

  @override
  Future<List<SourcePreference>> getPreference() async => const [];

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async =>
      false;
}

/// A playable [Video] for an add-on's stream object, or null for one that
/// only opens another app or website.
Video? stremioVideo(
  Map stream,
  String hoster,
  num? episode,
  List<Track> subtitles,
) {
  final hints = stream['behaviorHints'] is Map
      ? stream['behaviorHints'] as Map
      : const {};
  final label = '${stream['name'] ?? ''}'
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final about = '${stream['description'] ?? stream['title'] ?? ''}'.trim();

  final String url;
  if (stream['url'] case final String direct when direct.isNotEmpty) {
    url = direct;
  } else if (stream['infoHash'] case final String hash when hash.isNotEmpty) {
    url = TorrentLink.magnet(
      hash,
      name: about.split('\n').first,
      trackers: [
        for (final s in stream['sources'] as List? ?? const [])
          if ('$s'.startsWith('tracker:')) '$s'.substring(8),
      ],
      file: hints['filename']?.toString(),
      episode: episode,
    );
  } else {
    return null;
  }

  final proxy = hints['proxyHeaders'];
  final headers = proxy is Map ? proxy['request'] : null;
  return Video(
    about.isEmpty ? label : about,
    url,
    label,
    headers: headers is Map
        ? {for (final e in headers.entries) '${e.key}': '${e.value}'}
        : null,
    subtitles: [
      ...StremioSourceMethods._tracks(stream['subtitles'] as List? ?? const []),
      ...subtitles,
    ],
    hoster: hoster,
  );
}
