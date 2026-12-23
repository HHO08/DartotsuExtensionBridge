import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../Engines/TorrentEngine/TorrentLink.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/DEpisode.dart';
import '../../Models/DMedia.dart';
import '../../Models/Page.dart';
import '../../Models/Video.dart';
import '../Stremio/StremioCatalogs.dart';
import 'Models/Source.dart';
import 'SeanimeMedia.dart';
import 'SeanimeSourceMethods.dart';

/// A torrent provider: it searches torrents of a title, so the titles and
/// their episodes come from [StremioCatalogs].
class SeanimeTorrentMethods extends SourceMethods
    with PublicCatalogSource, SeanimePlugin {
  SeanimeTorrentMethods(this.source);

  @override
  final SeanimeSource source;

  /// Adds the title to the episodes, which torrents are searched by.
  @override
  Future<DMedia> getDetail(DMedia media) async {
    final detail = await super.getDetail(media);
    for (final episode in detail.episodes ?? const <DEpisode>[]) {
      episode.url = jsonEncode({
        'title': detail.title,
        'movie': StremioVideo.parse(episode.url!).type == 'movie',
      });
    }
    return detail;
  }

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async {
    final wanted = jsonDecode(episode.url ?? '') as Map;
    final media = await SeanimeMedia.named('${wanted['title']}');
    final number = num.tryParse(episode.episodeNumber) ?? 1;
    final movie = wanted['movie'] == true;

    final torrents = await _find(media, number, movie);
    final playable = sortTorrents(torrents, '${wanted['title']}');
    final links = await Future.wait([
      for (final t in playable.take(40)) _link(t),
    ]);
    return [
      for (final (i, link) in links.indexed)
        if (link != null) _video(playable[i], link, movie ? null : number),
    ];
  }

  Future<Iterable<Map>> _find(Map media, num number, bool movie) async {
    final settings = await settingsOf();
    final Object? found;
    if (settings['canSmartSearch'] == true) {
      final ids = await SeanimeMedia.anidbIds(media['id'] as int, number);
      found = await call('smartSearch', [
        {
          'media': media,
          'query': '',
          'batch': false,
          'episodeNumber': number,
          'resolution': '',
          'anidbAID': ids.anime,
          'anidbEID': ids.episode,
          'bestReleases': false,
        },
      ]);
    } else {
      final title = '${media['romajiTitle'] ?? media['englishTitle']}';
      final episode = number % 1 == 0
          ? '${number.toInt()}'.padLeft(2, '0')
          : '$number';
      found = await call('search', [
        {'media': media, 'query': movie ? title : '$title $episode'},
      ]);
    }
    return found is List ? found.whereType<Map>() : const [];
  }

  static final _seasonNumber = RegExp(
    r'\bs(\d{1,2})(?:\b|e\d)|\bseason (\d{1,2})\b|\b(\d)(?:st|nd|rd|th) season\b',
    caseSensitive: false,
  );

  static int? _seasonIn(String name) {
    final match = _seasonNumber.firstMatch(name);
    return int.tryParse(match?[1] ?? match?[2] ?? match?[3] ?? '');
  }

  /// The torrents with the most seeders first. The ones named after another
  /// season than the [title] come last: searches find all of them, and every
  /// season has its own title.
  @visibleForTesting
  static List<Map> sortTorrents(Iterable<Map> torrents, String title) {
    final season = _seasonIn(title) ?? 1;
    int other(Map torrent) =>
        (_seasonIn('${torrent['name']}') ?? season) == season ? 0 : 1;
    return torrents.toList()..sort((a, b) {
      final order = other(a).compareTo(other(b));
      return order != 0 ? order : _seeders(b).compareTo(_seeders(a));
    });
  }

  static num _seeders(Map torrent) =>
      num.tryParse('${torrent['seeders']}') ?? 0;

  Future<String?> _link(Map torrent) async {
    if (torrent['magnetLink'] case final String magnet
        when magnet.startsWith('magnet:')) {
      // Some extensions pass on what they read from a page's HTML.
      return magnet.replaceAll('&amp;', '&');
    }
    if (torrent['infoHash'] case final String hash when hash.isNotEmpty) {
      return TorrentLink.magnet(hash, name: '${torrent['name']}');
    }
    try {
      final magnet = await call('getTorrentMagnetLink', [torrent]);
      if (magnet is String && magnet.startsWith('magnet:')) {
        return magnet.replaceAll('&amp;', '&');
      }
    } catch (e) {
      Logger.log('${source.name} has no magnet for ${torrent['name']}: $e');
    }
    return null;
  }

  static Video _video(Map torrent, String link, num? episode) {
    String text(String key) => switch (torrent[key]) {
      null || '' || 0 => '',
      final value => '$value',
    };
    return Video(
      text('name'),
      TorrentLink.withFile(link, episode: episode),
      [
        text('resolution'),
        if (torrent['isBestRelease'] == true) 'Best release',
        if (torrent['isBatch'] == true) 'Batch',
        text('formattedSize'),
        if (_seeders(torrent) > 0) '${_seeders(torrent)} seeders',
      ].where((part) => part.isNotEmpty).join(' • '),
    );
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) async => const [];
}
