import 'dart:async';
import 'dart:convert';

import '../../Engines/JavaScriptEngine/PluginWorker.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/DEpisode.dart';
import '../../Models/DMedia.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import '../Nuvio/NuvioSourceMethods.dart' show pluginPreference;
import '../Shared/ScriptSource.dart';
import 'Models/Source.dart';
import 'SeanimeMedia.dart';

/// Calling an extension and its settings, the same for every kind.
mixin SeanimePlugin on SourceMethods {
  @override
  SeanimeSource get source;

  PluginSettings get _settings =>
      PluginSettings('seanime-settings-${source.id}');

  /// The settings as extensions get them: always as text.
  Map<String, String> get _values {
    final changed = _settings.values;
    return {
      for (final field in source.fields)
        '${field['name']}':
            '${changed['${field['name']}'] ?? field['default'] ?? ''}',
    };
  }

  /// Runs [method]. Settings are also written into the code, where it has
  /// their name in `{{}}`.
  Future<Object?> call(String method, [List<Object?> args = const []]) {
    final values = _values;
    var code = source.sourceCode ?? '';
    values.forEach((name, value) => code = code.replaceAll('{{$name}}', value));
    return PluginRuntime.of(
      source.id!,
      kind: PluginKind.seanime,
      name: source.name ?? 'Seanime',
      code: code,
      options: {'typescript': source.typescript},
    ).call(method, [args, values]);
  }

  Future<Map> settingsOf() async {
    final settings = await call('getSettings');
    return settings is Map ? settings : const {};
  }

  @override
  Future<List<SourcePreference>> getPreference() async {
    final values = _values;
    return [
      for (final field in source.fields)
        ?pluginPreference({
          'key': field['name'],
          'label': field['label'],
          'type': field['type'],
          'options': field['options'],
        }, values['${field['name']}']),
    ];
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    final key = pref.key;
    if (key == null) return false;
    _settings[key] = '$value';
    return true;
  }

  @override
  Future<String?> getNovelContent(DEpisode episode) async => null;
}

/// A streaming or manga provider.
class SeanimeSourceMethods extends SourceMethods with SeanimePlugin {
  SeanimeSourceMethods(this.source);

  @override
  final SeanimeSource source;

  bool get _manga => source.kind == SeanimeKind.manga;

  static Iterable<Map> _maps(Object? list) =>
      list is List ? list.whereType<Map>() : const [];

  // Providers can only search.
  @override
  Future<Pages> getPopular(int page) => search('One Piece', page, const []);

  @override
  Future<Pages> getLatestUpdates(int page) => getPopular(page);

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters) async {
    if (page > 1 || query.trim().isEmpty) return Pages(list: []);
    final results = _manga
        ? [
            for (final r in _maps(
              await call('search', [
                {'query': query, 'year': 0},
              ]),
            ))
              _entry(r),
          ]
        : await _searchAnime(query);
    return Pages(list: results);
  }

  /// Subbed and dubbed versions are separate searches.
  Future<List<DMedia>> _searchAnime(String query) async {
    final usesMedia = source.sourceCode?.contains('media') ?? false;
    final media = usesMedia
        ? await SeanimeMedia.named(query)
        : <String, dynamic>{'id': 0, 'synonyms': const []};
    final year = (media['startDate'] as Map?)?['year'] ?? 0;
    Future<Iterable<Map>> find({required bool dub}) async => _maps(
      await call('search', [
        {'query': query, 'media': media, 'dub': dub, 'year': year},
      ]),
    );

    final dubs = (await settingsOf())['supportsDub'] == true
        ? find(dub: true).catchError((Object e) {
            Logger.log('${source.name} found no dubs for "$query": $e');
            return const <Map>[];
          })
        : null;
    Object? failure;
    var subs = const Iterable<Map>.empty();
    try {
      subs = await find(dub: false);
    } catch (e) {
      failure = e;
    }
    final seen = {for (final r in subs) '${r['id']}'};
    final results = [
      for (final r in subs) _entry(r),
      for (final r in await dubs ?? const <Map>[])
        if (seen.add('${r['id']}')) _entry(r, dub: true),
    ];
    if (results.isEmpty && failure != null) throw failure;
    return results;
  }

  static DMedia _entry(Map result, {bool dub = false}) {
    final title = '${result['title'] ?? ''}'.trim();
    final image = result['image'];
    return DMedia(
      title: dub && !title.toLowerCase().contains('dub')
          ? '$title (Dub)'
          : title,
      url: '${result['id']}',
      cover: image is String && image.startsWith('http') ? image : null,
    );
  }

  static num _number(Object? value) => num.tryParse('$value') ?? 0;

  static String _label(num number) =>
      number % 1 == 0 ? '${number.toInt()}' : '$number';

  @override
  Future<DMedia> getDetail(DMedia media) async {
    final found = [
      ..._maps(
        await call(_manga ? 'findChapters' : 'findEpisodes', [media.url]),
      ),
    ];
    // Newest first. Providers list either way.
    final order = _manga && found.every((c) => c['index'] is num)
        ? (Map c) => c['index'] as num
        : (Map c) => _number(c[_manga ? 'chapter' : 'number']);
    final sorted = found.indexed.toList()
      ..sort((a, b) {
        final byNumber = order(b.$2).compareTo(order(a.$2));
        return byNumber != 0 ? byNumber : a.$1.compareTo(b.$1);
      });
    return DMedia(
      title: media.title,
      url: media.url,
      cover: media.cover,
      description: media.description,
      genre: media.genre,
      episodes: [
        for (final (_, e) in sorted) _manga ? _chapter(e) : _episode(e),
      ],
    );
  }

  static DEpisode _episode(Map episode) => DEpisode(
    url: jsonEncode(episode),
    name: episode['title']?.toString(),
    episodeNumber: _label(_number(episode['number'])),
    thumbnail: episode['image']?.toString(),
  );

  static DEpisode _chapter(Map chapter) {
    final number = num.tryParse('${chapter['chapter']}');
    final from = {
      for (final key in const ['scanlator', 'language'])
        if ('${chapter[key] ?? ''}'.trim() case final part when part.isNotEmpty)
          part,
    };
    return DEpisode(
      url: '${chapter['id']}',
      name: '${chapter['title'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim(),
      episodeNumber: number == null ? '' : _label(number),
      scanlator: from.isEmpty ? null : from.join(' • '),
      dateUpload: DateTime.tryParse(
        '${chapter['updatedAt'] ?? ''}',
      )?.millisecondsSinceEpoch.toString(),
    );
  }

  static const _serversAtOnce = 3;

  /// Each server's streams as they arrive.
  @override
  Stream<List<Video>> getVideoStream(DEpisode episode) async* {
    final details = jsonDecode(episode.url ?? '');
    final listed = (await settingsOf())['episodeServers'];
    final servers = [
      if (listed is List && listed.isNotEmpty)
        for (final s in listed) '$s'
      else
        'default',
    ];

    final batches = StreamController<List<Video>>();
    Object? failure;
    var found = false;
    var stopped = false;
    Future<void> work() async {
      while (servers.isNotEmpty && !stopped) {
        final server = servers.removeAt(0);
        try {
          final videos = _videos(
            await call('findEpisodeServer', [details, server]),
            server,
          );
          if (videos.isNotEmpty) batches.add(videos);
        } catch (e) {
          Logger.log('${source.name} has nothing on $server: $e');
          failure ??= e;
        }
      }
    }

    unawaited(
      Future.wait([
        for (var i = 0; i < _serversAtOnce; i++) work(),
      ]).whenComplete(batches.close),
    );
    final seen = <String>{};
    try {
      await for (final batch in batches.stream) {
        final fresh = [
          for (final v in batch)
            if (seen.add(v.url)) v,
        ];
        if (fresh.isEmpty) continue;
        found = true;
        yield fresh;
      }
    } finally {
      stopped = true;
    }
    if (!found && failure != null) throw failure!;
  }

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async => [
    for (final batch in await getVideoStream(episode).toList()) ...batch,
  ];

  static Map<String, String> _headers(Object? headers) => {
    if (headers is Map)
      for (final e in headers.entries)
        if (e.value != null &&
            !const {'', 'null', 'undefined'}.contains('${e.value}'))
          '${e.key}': '${e.value}',
  };

  static List<Video> _videos(Object? result, String server) {
    if (result is! Map) return const [];
    final name = switch ('${result['server'] ?? ''}') {
      '' || 'default' => server,
      final name => name,
    };
    final headers = _headers(result['headers']);
    return [
      for (final v in _maps(result['videoSources']))
        if ('${v['url'] ?? ''}'.startsWith('http'))
          Video(
            name,
            '${v['url']}',
            [
              for (final key in const ['quality', 'label'])
                if (v[key] != null && '${v[key]}'.isNotEmpty) '${v[key]}',
            ].join(' • '),
            headers: {...headers, ..._headers(v['headers'])},
            subtitles: [
              for (final s in _maps(v['subtitles']))
                if ('${s['url'] ?? ''}'.isNotEmpty)
                  Track(
                    file: '${s['url']}',
                    label: '${s['language'] ?? s['label'] ?? s['id']}',
                  ),
            ],
            hoster: name,
          ),
    ];
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) async {
    final pages = [
      ..._maps(await call('findChapterPages', [episode.url])),
    ]..sort((a, b) => _number(a['index']).compareTo(_number(b['index'])));
    return pagesWithHeaders([
      for (final p in pages)
        if ('${p['url'] ?? ''}'.isNotEmpty)
          PageUrl('${p['url']}', headers: _headers(p['headers'])),
    ], baseUrl: source.baseUrl);
  }
}
