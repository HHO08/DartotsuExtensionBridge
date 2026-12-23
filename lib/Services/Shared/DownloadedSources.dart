import '../../Extensions/Extensions.dart';
import '../../Logger.dart';
import '../../Models/Source.dart';
import 'SimpleInstalledSourceStore.dart';

/// Installing, updating and removing sources that are a file each (a script or
/// a manifest), kept with the installed source.
mixin DownloadedSources<T extends Source>
    on Extension, SimpleInstalledSourceStore<T> {
  /// Fills in what [source], as listed by its repository, needs to run.
  Future<void> download(T source);

  /// Called when the installed copy of [source] was replaced or removed.
  void onReplaced(T source) {}

  Future<void> _showAvailable(ItemType type) async =>
      state(type).available.value = await fetchExtensions(type);

  void _showInstalled(ItemType type) =>
      state(type).installed.value = loadInstalled(type);

  @override
  Future<void> fetchAnimeExtensions() async {
    await super.fetchAnimeExtensions();
    await _showAvailable(ItemType.anime);
  }

  @override
  Future<void> fetchMangaExtensions() async {
    await super.fetchMangaExtensions();
    await _showAvailable(ItemType.manga);
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    await super.fetchInstalledAnimeExtensions();
    _showInstalled(ItemType.anime);
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    await super.fetchInstalledMangaExtensions();
    _showInstalled(ItemType.manga);
  }

  void _commit(List<T> installed, ItemType type) {
    saveInstalled(installed, type);
    state(type).installed.value = List.unmodifiable(installed);
    final ids = {for (final s in installed) s.id};
    state(type).available.value = List.unmodifiable(
      state(type).rawAvailable.value.where((s) => !ids.contains(s.id)),
    );
  }

  @override
  Stream<double> installSource(Source source) => progressStream((_) async {
    final fresh = source as T;
    try {
      await download(fresh);
      final type = fresh.itemType!;
      _commit([
        ...loadInstalled(type).where((s) => s.id != fresh.id),
        fresh,
      ], type);
    } catch (e) {
      Logger.log('Could not install ${source.name}: $e');
      rethrow;
    }
  });

  @override
  Future<void> uninstallSource(Source source) async {
    final type = source.itemType!;
    _commit([...loadInstalled(type).where((s) => s.id != source.id)], type);
    onReplaced(source as T);
  }

  /// Replaces the installed source with its current listing, whose links may
  /// have changed as well as its version.
  @override
  Stream<double> updateSource(Source source) => progressStream((_) async {
    final type = source.itemType!;
    try {
      final fresh = await _listingOf(source, type);
      await download(fresh);
      fresh.hasUpdate = false;
      onReplaced(fresh);
      _commit([
        for (final s in loadInstalled(type)) s.id == fresh.id ? fresh : s,
      ], type);
    } catch (e) {
      Logger.log('Could not update ${source.name}: $e');
      rethrow;
    }
  });

  Future<T> _listingOf(Source source, ItemType type) async {
    final repo = source.repo;
    final listed = [
      ...state(type).rawAvailable.value,
      if (repo != null &&
          !state(type).rawAvailable.value.any((s) => s.id == source.id))
        ...await fetchRepo(Repo(url: repo), type),
    ];
    for (final s in listed) {
      if (s.id == source.id) return s as T;
    }
    throw Exception('${source.name} is no longer in its repository');
  }

  @override
  void detectUpdates(List<Source> available, ItemType type) {
    final listed = {for (final s in available) s.id: s.version};
    final installed = loadInstalled(type);
    var changed = false;
    for (final s in installed) {
      final version = listed[s.id];
      if (version == null) continue;
      final newer = compareVersions(version, s.version ?? '0') > 0;
      if (newer == (s.hasUpdate ?? false) &&
          (!newer || version == s.versionLast)) {
        continue;
      }
      s
        ..hasUpdate = newer
        ..versionLast = version;
      changed = true;
    }
    if (!changed) return;
    saveInstalled(installed, type);
    state(type).installed.value = List.unmodifiable(installed);
  }
}
