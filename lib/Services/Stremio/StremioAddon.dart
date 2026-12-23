import 'dart:convert';

import '../../Network/MClient.dart';

/// One of an add-on's catalogs.
class StremioCatalog {
  StremioCatalog(Map catalog)
    : type = '${catalog['type']}',
      id = '${catalog['id']}',
      name = '${catalog['name'] ?? catalog['id']}',
      _extra = [
        for (final e in catalog['extra'] as List? ?? const [])
          if (e is Map) e,
        // The older way to declare them.
        if (catalog['extra'] == null)
          for (final e in catalog['extraSupported'] as List? ?? const [])
            {
              'name': e,
              'isRequired':
                  (catalog['extraRequired'] as List?)?.contains(e) ?? false,
            },
      ];

  final String type;
  final String id;
  final String name;
  final List<Map> _extra;

  bool supports(String extra) => _extra.any((e) => e['name'] == extra);

  bool get _searchOnly =>
      _extra.any((e) => e['name'] == 'search' && e['isRequired'] == true);

  /// The extras to send when browsing: the first option of each required one.
  /// Null when a required one has nothing to choose from.
  Map<String, String>? get browseExtra {
    if (_searchOnly) return null;
    final extra = <String, String>{};
    for (final e in _extra) {
      if (e['isRequired'] != true) continue;
      final options = e['options'];
      if (options is! List || options.isEmpty) return null;
      extra['${e['name']}'] = '${options.first}';
    }
    return extra;
  }
}

/// A Stremio add-on: a web service described by a manifest. See
/// https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/protocol.md
class StremioAddon {
  StremioAddon(this.manifestUrl, this.manifest);

  static final _client = MClient.init();

  final String manifestUrl;
  final Map<String, dynamic> manifest;

  String get name => '${manifest['name'] ?? ''}'.trim();

  String get baseUrl =>
      manifestUrl.split('?').first.replaceFirst(RegExp(r'/[^/]*\.json$'), '');

  late final List<StremioCatalog> catalogs = [
    for (final c in manifest['catalogs'] as List? ?? const [])
      if (c is Map) StremioCatalog(c),
  ];

  /// Whether the add-on answers for [resource], and for that [type] and [id].
  bool serves(String resource, {String? type, String? id}) {
    for (final entry in manifest['resources'] as List? ?? const []) {
      final own = entry is Map ? entry : const {};
      if ((entry is Map ? entry['name'] : entry) != resource) continue;
      final types = own['types'] ?? manifest['types'];
      final prefixes = own['idPrefixes'] ?? manifest['idPrefixes'];
      final typeFits =
          type == null ||
          types is! List ||
          types.isEmpty ||
          types.contains(type);
      final idFits =
          id == null ||
          prefixes is! List ||
          prefixes.isEmpty ||
          prefixes.any((p) => id.startsWith('$p'));
      if (typeFits && idFits) return true;
    }
    return false;
  }

  Future<Map<String, dynamic>> _get(
    String resource,
    String type,
    String id, {
    Map<String, String> extra = const {},
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final path = [
      resource,
      Uri.encodeComponent(type),
      Uri.encodeComponent(id),
      if (extra.isNotEmpty)
        [
          for (final e in extra.entries)
            '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
        ].join('&'),
    ].join('/');
    final query = Uri.parse(manifestUrl).query;
    final response = await _client
        .get(Uri.parse('$baseUrl/$path.json${query.isEmpty ? '' : '?$query'}'))
        .timeout(timeout);
    if (response.statusCode != 200) {
      throw Exception('$name answered with HTTP ${response.statusCode}');
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    return body is Map<String, dynamic> ? body : const {};
  }

  static List<Map<String, dynamic>> _maps(Object? list) => [
    if (list is List)
      for (final e in list)
        if (e is Map) e.cast<String, dynamic>(),
  ];

  Future<List<Map<String, dynamic>>> catalog(
    StremioCatalog catalog,
    Map<String, String> extra,
  ) async => _maps(
    (await _get('catalog', catalog.type, catalog.id, extra: extra))['metas'],
  );

  Future<Map<String, dynamic>?> meta(String type, String id) async {
    final meta = (await _get('meta', type, id))['meta'];
    return meta is Map && meta['id'] != null
        ? meta.cast<String, dynamic>()
        : null;
  }

  Future<List<Map<String, dynamic>>> streams(String type, String id) async =>
      _maps(
        (await _get(
          'stream',
          type,
          id,
          timeout: const Duration(seconds: 45),
        ))['streams'],
      );

  Future<List<Map<String, dynamic>>> subtitles(String type, String id) async =>
      _maps((await _get('subtitles', type, id))['subtitles']);
}
