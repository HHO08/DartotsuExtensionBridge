import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../Extensions/RepoGuard.dart';
import '../../Models/Source.dart';
import '../../Settings/KvStore.dart';

/// A source that is a JavaScript file, kept with the source once installed.
class ScriptSource extends Source {
  /// The plugin's id in its repository; [id] also names the repository.
  String? pluginId;
  String? sourceCode;
  String? sourceCodeUrl;

  ScriptSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.itemType,
    super.repo,
    this.pluginId,
    this.sourceCode,
    this.sourceCodeUrl,
  }) : super(versionLast: version);

  ScriptSource.fromJson(super.json)
    : pluginId = json['pluginId'],
      sourceCode = json['sourceCode'],
      sourceCodeUrl = json['sourceCodeUrl'],
      super.fromJson();

  @override
  Map<String, dynamic> toJson() => {
    ...super.toJson(),
    'pluginId': pluginId,
    'sourceCode': sourceCode,
    'sourceCodeUrl': sourceCodeUrl,
  };
}

/// The plugin settings the user changed, by plugin.
class PluginSettings {
  const PluginSettings(this._key);

  final String _key;

  Map<String, dynamic> get values {
    try {
      final stored = getVal<String>(_key);
      return stored == null ? {} : jsonDecode(stored) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  void operator []=(String name, Object? value) =>
      setVal(_key, jsonEncode({...values, name: value}));
}

Future<String> downloadScript(http.Client client, String? url) async {
  if (url == null || url.isEmpty) {
    throw const RepoException('The repository has no link to this extension.');
  }
  final response = await client.get(Uri.parse(url));
  if (response.statusCode != 200) {
    throw RepoException(
      'The extension could not be downloaded (HTTP ${response.statusCode}).',
    );
  }
  final code = utf8.decode(response.bodyBytes, allowMalformed: true);
  if (code.trim().isEmpty || looksLikeWebPage(response.bodyBytes)) {
    throw const RepoException('The extension file is empty or not a script.');
  }
  return code;
}
