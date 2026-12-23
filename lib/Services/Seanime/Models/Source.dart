import '../../Shared/ScriptSource.dart';

/// The kinds of Seanime extension that can be used as a source.
enum SeanimeKind {
  stream('onlinestream-provider'),
  torrent('anime-torrent-provider'),
  manga('manga-provider');

  const SeanimeKind(this.type);

  /// The `type` in the extension's manifest.
  final String type;
}

class SeanimeSource extends ScriptSource {
  SeanimeKind kind;
  String? manifestUrl;
  bool typescript;

  /// The settings the extension declares: `name`, `label`, `type`, `default`
  /// and `options`.
  List<Map<String, dynamic>> fields;

  SeanimeSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.itemType,
    super.repo,
    super.pluginId,
    super.sourceCodeUrl,
    required this.kind,
    this.manifestUrl,
    this.typescript = true,
    this.fields = const [],
  });

  SeanimeSource.fromJson(super.json)
    : kind = SeanimeKind.values.byName(json['kind']),
      manifestUrl = json['manifestUrl'],
      typescript = json['typescript'] != false,
      fields = [
        for (final f in json['fields'] as List? ?? const [])
          (f as Map).cast<String, dynamic>(),
      ],
      super.fromJson();

  @override
  Map<String, dynamic> toJson() => {
    ...super.toJson(),
    'kind': kind.name,
    'manifestUrl': manifestUrl,
    'typescript': typescript,
    'fields': fields,
  };
}
