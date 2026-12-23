import 'dart:convert';

import '../../Logger.dart';
import '../../Network/MClient.dart';

/// The AniList entry Seanime hands its providers along with a search.
class SeanimeMedia {
  SeanimeMedia._();

  static final _client = MClient.init();
  static final _found = <String, Map<String, dynamic>>{};

  static const _query = r'''
query ($search: String) {
  Media(search: $search, type: ANIME) {
    id idMal status format episodes synonyms isAdult
    title { romaji english }
    startDate { year month day }
  }
}''';

  /// The entry named [title], or one with only a title when AniList has none.
  static Future<Map<String, dynamic>> named(String title) async {
    if (_found[title] case final known?) return known;
    try {
      final response = await _client
          .post(
            Uri.parse('https://graphql.anilist.co'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'query': _query,
              'variables': {'search': title},
            }),
          )
          .timeout(const Duration(seconds: 10));
      final media = switch (jsonDecode(utf8.decode(response.bodyBytes))) {
        {'data': {'Media': final Map media}} => media,
        _ => null,
      };
      if (media != null) {
        final names = media['title'] as Map;
        return _found[title] = {
          'id': media['id'],
          'idMal': ?media['idMal'],
          'status': media['status'],
          'format': media['format'],
          'englishTitle': ?names['english'],
          'romajiTitle': ?names['romaji'],
          'episodeCount': media['episodes'] ?? 0,
          'absoluteSeasonOffset': 0,
          'synonyms': media['synonyms'] ?? const [],
          'isAdult': media['isAdult'] ?? false,
          'startDate': media['startDate'],
        };
      }
    } catch (e) {
      Logger.log('Could not look up "$title" on AniList: $e');
    }
    return {
      'id': 0,
      'englishTitle': title,
      'romajiTitle': title,
      'episodeCount': 0,
      'absoluteSeasonOffset': 0,
      'synonyms': const [],
      'isAdult': false,
    };
  }

  /// The AniDB ids of an anime and one of its episodes, 0 when not known.
  static Future<({int anime, int episode})> anidbIds(
    int anilistId,
    num episode,
  ) async {
    if (anilistId > 0) {
      try {
        final response = await _client
            .get(
              Uri.parse('https://api.ani.zip/mappings?anilist_id=$anilistId'),
            )
            .timeout(const Duration(seconds: 8));
        final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
        return (
          anime: _int((json['mappings'] as Map?)?['anidb_id']),
          episode: _int((json['episodes'] as Map?)?['$episode']?['anidbEid']),
        );
      } catch (e) {
        Logger.log('No AniDB ids for AniList entry $anilistId: $e');
      }
    }
    return (anime: 0, episode: 0);
  }

  static int _int(Object? value) => int.tryParse('$value') ?? 0;
}
