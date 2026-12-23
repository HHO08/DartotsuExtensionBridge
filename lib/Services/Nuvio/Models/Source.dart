import '../../Shared/ScriptSource.dart';

class NuvioSource extends ScriptSource {
  /// `movie` and `tv`; empty when the plugin doesn't say.
  List<String> types;

  NuvioSource({
    super.id,
    super.name,
    super.lang,
    super.iconUrl,
    super.version,
    super.itemType,
    super.repo,
    super.pluginId,
    super.sourceCodeUrl,
    this.types = const [],
  });

  NuvioSource.fromJson(super.json)
    : types = [for (final t in json['types'] as List? ?? const []) '$t'],
      super.fromJson();

  @override
  Map<String, dynamic> toJson() => {...super.toJson(), 'types': types};
}
