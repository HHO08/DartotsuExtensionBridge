import 'dart:convert';
import 'dart:io';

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
import 'NuvioSourceMethods.dart';

/// Nuvio's local scrapers: scripts that find streams for a TMDB title.
class NuvioExtensions extends Extension
    with
        SimpleInstalledSourceStore<NuvioSource>,
        JsonRepoBackend,
        DownloadedSources<NuvioSource> {
  static final _client = MClient.init();

  @override
  http.Client get repoClient => _client;

  @override
  List<Source> Function((String body, String repoUrl, ItemType type))
  get parseRepoIsolate => parseNuvioRepo;

  @override
  Set<RepoFormat> get repoFormats => const {RepoFormat.nuvio};

  @override
  String get id => 'nuvio';

  @override
  String get name => 'Nuvio';

  @override
  String get icon =>
      'packages/dartotsu_extension_bridge/assets/images/nuvio.png';

  @override
  bool get supportsManga => false;

  @override
  bool get supportsNovel => false;

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories =>
      (NuvioSource, (source) => NuvioSourceMethods(source as NuvioSource));

  @override
  NuvioSource Function(Map<String, dynamic>) get sourceFromJson =>
      NuvioSource.fromJson;

  /// Repositories are also shared as the folder their manifest is in.
  @override
  Stream<double> addRepo(String repoUrl, ItemType type) {
    final url = repoUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    return super.addRepo(
      url.isEmpty || url.split('?').first.endsWith('.json')
          ? url
          : '$url/manifest.json',
      type,
    );
  }

  @override
  Repo repoFor(String url, String body, List<Source> sources) => Repo(
    url: url,
    name: switch (jsonDecode(body)) {
      {'name': final String name} when name.trim().isNotEmpty => name.trim(),
      _ => repoNameFromUrl(url),
    },
    extensions: '${sources.length}',
  );

  @override
  Future<void> download(NuvioSource source) async =>
      source.sourceCode = await downloadScript(_client, source.sourceCodeUrl);

  @override
  void onReplaced(NuvioSource source) => PluginRuntime.remove(source.id!);

  @override
  void dispose() {
    super.dispose();
    PluginRuntime.stopAll(PluginKind.nuvio);
  }

  @override
  Set<String> get schemes => {'nuvio'};

  @override
  Future<void> handleSchemes(Uri uri) =>
      addLinkedRepos({ItemType.anime: uri.queryParameters['url']});
}

List<Source> parseNuvioRepo((String body, String repoUrl, ItemType type) args) {
  final (body, repoUrl, type) = args;
  if (type != ItemType.anime) return const [];

  final decoded = jsonDecode(body);
  final scrapers = decoded is Map ? decoded['scrapers'] : null;
  if (scrapers is! List) return const [];
  final base = Uri.parse(repoUrl);

  return [
    for (final s in scrapers)
      if (s is Map &&
          s['id'] != null &&
          s['filename'] != null &&
          s['enabled'] != false &&
          !_lists(s['disabledPlatforms'], Platform.operatingSystem) &&
          (s['supportedPlatforms'] is! List ||
              _lists(s['supportedPlatforms'], Platform.operatingSystem)))
        NuvioSource(
          id: '${s['id']}@$repoUrl',
          pluginId: '${s['id']}',
          name: '${s['name'] ?? s['id']}',
          lang: switch (s['contentLanguage']) {
            [final language] => '$language',
            _ => 'all',
          },
          iconUrl: '${s['logo'] ?? ''}',
          version: '${s['version'] ?? '0.0.1'}',
          itemType: ItemType.anime,
          repo: repoUrl,
          sourceCodeUrl: base.resolve('${s['filename']}').toString(),
          types: [
            for (final t in s['supportedTypes'] as List? ?? const [])
              if (t == 'series') 'tv' else '$t',
          ],
        ),
  ];
}

bool _lists(Object? platforms, String platform) =>
    platforms is List && platforms.contains(platform);
