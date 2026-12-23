import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../Engines/JavaScriptEngine/PluginWorker.dart';
import '../../Extensions/Extensions.dart';
import '../../Extensions/RepoGuard.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Models/Source.dart';
import '../../Network/MClient.dart';
import '../Shared/DownloadedSources.dart';
import '../Shared/JsonRepoBackend.dart';
import '../Shared/ScriptSource.dart';
import '../Shared/SimpleInstalledSourceStore.dart';
import 'Models/Source.dart';
import 'SeanimeSourceMethods.dart';
import 'SeanimeTorrentMethods.dart';

/// Seanime's streaming, torrent and manga providers. A repository is a
/// marketplace, which lists extensions, or the manifest of a single one.
class SeanimeExtensions extends Extension
    with
        SimpleInstalledSourceStore<SeanimeSource>,
        JsonRepoBackend,
        DownloadedSources<SeanimeSource> {
  static final _client = MClient.init();

  @override
  http.Client get repoClient => _client;

  @override
  List<Source> Function((String body, String repoUrl, ItemType type))
  get parseRepoIsolate => parseSeanimeRepo;

  @override
  Set<RepoFormat> get repoFormats => const {RepoFormat.seanime};

  @override
  String get id => 'seanime';

  @override
  String get name => 'Seanime';

  @override
  String get icon =>
      'packages/dartotsu_extension_bridge/assets/images/seanime.png';

  @override
  bool get supportsNovel => false;

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories => (
    SeanimeSource,
    (source) => switch (source as SeanimeSource) {
      SeanimeSource(kind: SeanimeKind.torrent) => SeanimeTorrentMethods(source),
      _ => SeanimeSourceMethods(source),
    },
  );

  @override
  SeanimeSource Function(Map<String, dynamic>) get sourceFromJson =>
      SeanimeSource.fromJson;

  /// The manifest has what a marketplace leaves out: the settings, and for
  /// some extensions the code itself.
  @override
  Future<void> download(SeanimeSource source) async {
    final manifest = await _manifest(source);
    final config = manifest['userConfig'];
    source.fields = [
      if (config is Map)
        for (final field in config['fields'] as List? ?? const [])
          if (field is Map && field['name'] != null)
            field.cast<String, dynamic>(),
    ];
    if (manifest['language'] case final String language) {
      source.typescript = language != 'javascript';
    }
    source.sourceCode = switch (manifest['payload']) {
      final String code when code.trim().isNotEmpty => code,
      _ => await downloadScript(_client, switch (manifest['payloadURI']) {
        final String url when url.isNotEmpty => url,
        _ => source.sourceCodeUrl,
      }),
    };
  }

  Future<Map> _manifest(SeanimeSource source) async {
    final url = source.manifestUrl;
    if (url == null || url.isEmpty) return const {};
    try {
      return jsonDecode(await downloadScript(_client, url)) as Map;
    } catch (_) {
      if (source.sourceCodeUrl?.isEmpty ?? true) rethrow;
      return const {};
    }
  }

  @override
  void onReplaced(SeanimeSource source) => PluginRuntime.remove(source.id!);

  @override
  void dispose() {
    super.dispose();
    PluginRuntime.stopAll(PluginKind.seanime);
  }

  @override
  Set<String> get schemes => {'seanime'};

  @override
  Future<void> handleSchemes(Uri uri) {
    final url = uri.queryParameters['url'];
    return addLinkedRepos({ItemType.anime: url, ItemType.manga: url});
  }
}

List<Source> parseSeanimeRepo(
  (String body, String repoUrl, ItemType type) args,
) {
  final (body, repoUrl, type) = args;
  final Object? decoded = jsonDecode(body);
  final entries = switch (decoded) {
    {'type': String()} => [
      {'manifestURI': repoUrl, ...decoded},
    ],
    {'extensions': final List list} => list,
    final List list => list,
    _ => const [],
  };
  return [
    for (final e in entries)
      if (e is Map && e['id'] != null)
        for (final kind in SeanimeKind.values)
          if (kind.type == e['type'] &&
              (kind == SeanimeKind.manga) == (type == ItemType.manga) &&
              type != ItemType.novel)
            SeanimeSource(
              id: '${e['id']}@$repoUrl',
              pluginId: '${e['id']}',
              name: '${e['name'] ?? e['id']}',
              baseUrl: '${e['website'] ?? ''}',
              lang: switch ('${e['lang'] ?? ''}'.toLowerCase()) {
                '' || 'multi' => 'all',
                final language => language,
              },
              isNsfw: _adult.hasMatch('${e['name']} ${e['description']}'),
              iconUrl: '${e['icon'] ?? ''}',
              version: '${e['version'] ?? '0.0.1'}',
              itemType: type,
              repo: repoUrl,
              kind: kind,
              manifestUrl: '${e['manifestURI'] ?? ''}',
              sourceCodeUrl: '${e['payloadURI'] ?? ''}',
              typescript: e['language'] != 'javascript',
            ),
  ];
}

final _adult = RegExp(r'\b18\+|hentai|nsfw|porn', caseSensitive: false);
