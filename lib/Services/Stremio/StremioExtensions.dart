import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../Extensions/Extensions.dart';
import '../../Extensions/RepoGuard.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Models/Source.dart';
import '../../Network/MClient.dart';
import '../Shared/DownloadedSources.dart';
import '../Shared/JsonRepoBackend.dart';
import '../Shared/SimpleInstalledSourceStore.dart';
import 'Models/Source.dart';
import 'StremioSourceMethods.dart';

/// Stremio add-ons. A repository is an add-on's own link, or a collection
/// listing several (`https://api.strem.io/addonscollection.json`).
class StremioExtensions extends Extension
    with
        SimpleInstalledSourceStore<StremioSource>,
        JsonRepoBackend,
        DownloadedSources<StremioSource> {
  static final _client = MClient.init();

  @override
  http.Client get repoClient => _client;

  @override
  List<Source> Function((String body, String repoUrl, ItemType type))
  get parseRepoIsolate => parseStremioRepo;

  @override
  Set<RepoFormat> get repoFormats => const {RepoFormat.stremio};

  @override
  String get id => 'stremio';

  @override
  String get name => 'Stremio';

  @override
  String get icon =>
      'packages/dartotsu_extension_bridge/assets/images/stremio.svg';

  @override
  bool get supportsManga => false;

  @override
  bool get supportsNovel => false;

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories => (
    StremioSource,
    (source) => StremioSourceMethods(
      source as StremioSource,
      () => [for (final s in loadInstalled(ItemType.anime)) s.addon],
    ),
  );

  @override
  StremioSource Function(Map<String, dynamic>) get sourceFromJson =>
      StremioSource.fromJson;

  @override
  Stream<double> addRepo(String repoUrl, ItemType type) =>
      super.addRepo(stremioManifestUrl(repoUrl), type);

  @override
  Repo repoFor(String url, String body, List<Source> sources) => Repo(
    url: url,
    name: sources.length == 1 ? sources.first.name : Uri.parse(url).host,
    iconUrl: switch (sources) {
      [Source(:final iconUrl?)] when iconUrl.isNotEmpty => iconUrl,
      _ => null,
    },
    extensions: '${sources.length}',
  );

  @override
  Future<void> download(StremioSource source) async {
    final hints = source.manifest?['behaviorHints'];
    if (hints is Map && hints['configurationRequired'] == true) {
      throw RepoException(
        '${source.name} has to be set up first. Open '
        '${source.baseUrl}/configure in a browser and add the link it gives '
        'you.',
      );
    }
  }

  @override
  Set<String> get schemes => {'stremio'};

  @override
  Future<void> handleSchemes(Uri uri) => addLinkedRepos({
    ItemType.anime: uri.queryParameters['url'] ?? uri.toString(),
  });
}

/// The manifest behind a link as people share it: `stremio://…`, the add-on's
/// page or its configuration page.
String stremioManifestUrl(String link) {
  final text = link.trim().replaceFirst(
    RegExp('^stremio://', caseSensitive: false),
    'https://',
  );
  final query = text.indexOf('?');
  final path = (query < 0 ? text : text.substring(0, query)).replaceFirst(
    RegExp(r'(/configure)?/*$'),
    '',
  );
  if (path.isEmpty) return text;
  return [
    path,
    if (!path.endsWith('.json')) '/manifest.json',
    if (query >= 0) text.substring(query),
  ].join();
}

List<Source> parseStremioRepo(
  (String body, String repoUrl, ItemType type) args,
) {
  final (body, repoUrl, type) = args;
  if (type != ItemType.anime) return const [];

  final Object? decoded = jsonDecode(body);
  if (decoded is Map<String, dynamic> && _isManifest(decoded)) {
    return [StremioSource.ofManifest(decoded, repoUrl, repoUrl)];
  }
  final listed = decoded is Map ? decoded['addons'] : decoded;
  return [
    if (listed is List)
      for (final entry in listed)
        if (entry case {
          'transportUrl': final String url,
          'manifest': final Map<String, dynamic> manifest,
        } when _isManifest(manifest) && url.startsWith('https://'))
          StremioSource.ofManifest(manifest, url, repoUrl),
  ];
}

bool _isManifest(Map<String, dynamic> json) =>
    json['id'] != null && json['resources'] is List && json['types'] is List;
