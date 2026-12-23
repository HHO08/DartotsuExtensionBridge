import '../../Engines/JavaScriptEngine/PluginWorker.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/DEpisode.dart';
import '../../Models/Page.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import '../../Settings/KvStore.dart';
import '../Shared/ScriptSource.dart';
import '../Stremio/StremioCatalogs.dart';
import '../Stremio/StremioSourceMethods.dart';
import 'Models/Source.dart';

/// Runs a scraper. It only answers for a TMDB title, season and episode, so
/// everything before the streams comes from [StremioCatalogs].
class NuvioSourceMethods extends SourceMethods with PublicCatalogSource {
  NuvioSourceMethods(this.source);

  @override
  final NuvioSource source;

  PluginSettings get _settings => PluginSettings('nuvio-settings-${source.id}');

  PluginRuntime get _runtime => PluginRuntime.of(
    source.id!,
    kind: PluginKind.nuvio,
    name: source.name ?? 'Nuvio',
    code: source.sourceCode ?? '',
    options: {'id': source.pluginId},
  );

  static const _tmdbKey = 'nuvio-tmdb-key';

  /// Whether the scraper looks titles up on TMDB with the key of the app.
  bool get _usesAppKey =>
      source.sourceCode?.contains('globalThis.TMDB_API_KEY') ?? false;

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async {
    final video = StremioVideo.parse(episode.url ?? '');
    final imdb = video.imdb;
    final movie = video.type == 'movie' || imdb?.season == null;
    final type = movie ? 'movie' : 'tv';
    if (source.types.isNotEmpty && !source.types.contains(type)) {
      throw Exception('${source.name} only has ${movie ? 'series' : 'movies'}');
    }
    final tmdbId = imdb == null
        ? null
        : await StremioCatalogs.tmdbId(imdb.title, movie ? 'movie' : 'series');
    if (tmdbId == null) {
      throw Exception(
        'This title is not linked to TMDB, which ${source.name} needs. '
        'Try its other search result.',
      );
    }

    final streams = await _runtime.call('getStreams', [
      {
        'tmdbId': tmdbId,
        'mediaType': type,
        if (!movie) 'season': imdb!.season,
        if (!movie) 'episode': imdb!.episode,
      },
      _settings.values,
      getVal<String>(_tmdbKey) ?? '',
    ]);
    return [
      if (streams is List)
        for (final s in streams)
          if (s is Map) ?_video(s, num.tryParse(episode.episodeNumber)),
    ];
  }

  static final _archive = RegExp(r'\.(?:zip|rar|7z)\b', caseSensitive: false);

  Video? _video(Map stream, num? episode) {
    if (stream['infoHash'] != null && stream['url'] == null) {
      return stremioVideo(stream, source.name ?? '', episode, const []);
    }
    final url = '${stream['url'] ?? ''}';
    if (!url.startsWith('http') && !url.startsWith('magnet:')) return null;
    String text(Object? value) => value == null ? '' : '$value'.trim();
    final headers = stream['headers'];
    final name = text(stream['name']);
    final title = text(stream['title']);
    // Download sites also list season packs, which no player opens.
    if (_archive.hasMatch(url) || _archive.hasMatch(title)) return null;
    return Video(
      {name, title}.where((s) => s.isNotEmpty).join('\n'),
      url,
      [
        text(stream['quality']),
        text(stream['size']),
      ].where((s) => s.isNotEmpty && s != '0').join(' • '),
      headers: headers is Map
          ? {
              for (final e in headers.entries)
                if (e.value != null) '${e.key}': '${e.value}',
            }
          : null,
      subtitles: [
        for (final s in stream['subtitles'] as List? ?? const [])
          if (s is Map && s['url'] != null)
            Track(
              file: '${s['url']}',
              label:
                  '${s['label'] ?? s['name'] ?? s['language'] ?? s['lang'] ?? 'Subtitles'}',
            ),
      ],
    );
  }

  @override
  Future<List<SourcePreference>> getPreference() async {
    final values = _settings.values;
    Object? described;
    if (source.sourceCode?.contains('onSettings') ?? false) {
      try {
        described = await _runtime.call('settings', [values]);
      } catch (e) {
        Logger.log('${source.name} could not list its settings: $e');
      }
    }
    return [
      if (described is List)
        for (final field in described)
          if (field is Map && field['key'] != null)
            ?pluginPreference(
              field,
              values['${field['key']}'] ??
                  field['defaultValue'] ??
                  field['default'],
            ),
      if (_usesAppKey)
        SourcePreference(
          key: _tmdbKey,
          type: 'text',
          editTextPreference: EditTextPreference(
            title: 'TMDB API key',
            summary: 'For all Nuvio scrapers. Some find nothing without one.',
            value: getVal<String>(_tmdbKey) ?? '',
          ),
        ),
    ];
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    final key = pref.key;
    if (key == null) return false;
    if (key == _tmdbKey) {
      setVal(_tmdbKey, '$value'.trim());
    } else {
      _settings[key] = value;
    }
    return true;
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) async => const [];

  @override
  Future<String?> getNovelContent(DEpisode episode) async => null;
}

/// The preference for a setting a plugin describes as `key`, `type`, `label`,
/// `description` and `options`, or null when there is nothing to set.
SourcePreference? pluginPreference(Map field, Object? value) {
  final key = '${field['key']}';
  final title = '${field['label'] ?? field['name'] ?? key}';
  final summary = (field['description'] ?? field['placeholder'])?.toString();
  switch (field['type']) {
    case 'toggle' || 'switch' || 'checkbox' || 'boolean':
      return SourcePreference(
        key: key,
        type: 'switch',
        switchPreferenceCompat: SwitchPreferenceCompat(
          title: title,
          summary: summary,
          value: '$value' == 'true',
        ),
      );
    case 'select' || 'dropdown':
      final options = [
        for (final o in field['options'] as List? ?? const [])
          if (o is Map)
            ('${o['label'] ?? o['value']}', '${o['value']}')
          else
            ('$o', '$o'),
      ];
      final chosen = options.indexWhere((o) => o.$2 == '$value');
      return SourcePreference(
        key: key,
        type: 'list',
        listPreference: ListPreference(
          title: title,
          summary: summary,
          value: '${value ?? ''}',
          valueIndex: chosen < 0 ? null : chosen,
          entries: [for (final o in options) o.$1],
          entryValues: [for (final o in options) o.$2],
        ),
      );
    case 'text' || 'input' || 'password' || 'number':
      return SourcePreference(
        key: key,
        type: 'text',
        editTextPreference: EditTextPreference(
          title: title,
          summary: summary,
          value: '${value ?? ''}',
        ),
      );
  }
  return null;
}
