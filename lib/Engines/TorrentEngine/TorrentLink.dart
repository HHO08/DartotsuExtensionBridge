/// A magnet link that can also say which of the torrent's files is meant, in
/// `x.` parameters that torrent clients ignore.
class TorrentLink {
  const TorrentLink._(this.url, this.file, this.episode);

  /// Reads a link made by [magnet]; any other link comes back as it is.
  factory TorrentLink.parse(String link) {
    if (!link.toLowerCase().startsWith('magnet:?')) {
      return TorrentLink._(link, null, null);
    }
    String? file;
    double? episode;
    final kept = <String>[];
    for (final part in link.substring(8).split('&')) {
      final equals = part.indexOf('=');
      final name = equals < 0 ? part : part.substring(0, equals);
      if (name != _file && name != _episode) {
        kept.add(part);
        continue;
      }
      final value = Uri.decodeComponent(part.substring(equals + 1));
      if (name == _file) {
        file = value;
      } else {
        episode = double.tryParse(value);
      }
    }
    return TorrentLink._('magnet:?${kept.join('&')}', file, episode);
  }

  static const _file = 'x.file';
  static const _episode = 'x.episode';

  static const _trackers = [
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://open.demonii.com:1337/announce',
    'udp://open.stealth.si:80/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://exodus.desync.com:6969/announce',
    'http://nyaa.tracker.wf:7777/announce',
  ];

  static String magnet(
    String infoHash, {
    String? name,
    List<String> trackers = const [],
    String? file,
    num? episode,
  }) => withFile(
    'magnet:?${['xt=urn:btih:$infoHash', if (name != null) 'dn=${Uri.encodeComponent(name)}', for (final t in trackers.isEmpty ? _trackers : trackers) 'tr=${Uri.encodeComponent(t)}'].join('&')}',
    file: file,
    episode: episode,
  );

  /// Adds the wanted [file] or [episode] to a [magnet] link.
  static String withFile(String magnet, {String? file, num? episode}) => [
    magnet,
    if (file != null && file.isNotEmpty) '$_file=${Uri.encodeComponent(file)}',
    if (episode != null) '$_episode=$episode',
  ].join('&');

  /// The link to give a torrent client.
  final String url;

  /// The name of the wanted file.
  final String? file;

  /// The wanted episode, for when the file isn't known.
  final double? episode;
}
