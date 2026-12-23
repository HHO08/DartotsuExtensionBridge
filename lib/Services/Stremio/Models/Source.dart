import '../../../Models/Source.dart';
import '../StremioAddon.dart';

class StremioSource extends Source {
  /// The add-on's manifest and the link it was loaded from.
  Map<String, dynamic>? manifest;
  String? manifestUrl;

  StremioSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.versionLast,
    super.itemType,
    super.repo,
    super.hasUpdate,
    this.manifest,
    this.manifestUrl,
  });

  StremioSource.fromJson(super.json)
    : manifest = (json['manifest'] as Map?)?.cast<String, dynamic>(),
      manifestUrl = json['manifestUrl'],
      super.fromJson();

  /// Lists the add-on whose [manifest] is at [url].
  factory StremioSource.ofManifest(
    Map<String, dynamic> manifest,
    String url,
    String repo,
  ) {
    final hints = manifest['behaviorHints'];
    return StremioSource(
      id: '${manifest['id']}@$url',
      name: '${manifest['name'] ?? manifest['id']}'.trim(),
      baseUrl: StremioAddon(url, manifest).baseUrl,
      lang: 'all',
      isNsfw: hints is Map && hints['adult'] == true,
      iconUrl: '${manifest['logo'] ?? manifest['icon'] ?? ''}',
      version: '${manifest['version'] ?? '0.0.1'}',
      versionLast: '${manifest['version'] ?? '0.0.1'}',
      itemType: ItemType.anime,
      repo: repo,
      manifest: manifest,
      manifestUrl: url,
    );
  }

  StremioAddon get addon =>
      StremioAddon(manifestUrl ?? '', manifest ?? const {});

  @override
  Map<String, dynamic> toJson() => {
    ...super.toJson(),
    'manifest': manifest,
    'manifestUrl': manifestUrl,
  };
}
