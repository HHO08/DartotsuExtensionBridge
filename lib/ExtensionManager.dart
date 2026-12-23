import 'Network/CloudflareSolver.dart';
import 'dart:async';
import 'dart:io';

import 'package:get/get.dart';

import 'Extensions/Extensions.dart';
import 'Extensions/RepoGuard.dart';
import 'Extensions/SourceMethods.dart';
import 'Logger.dart';
import 'Models/Source.dart';
import 'Network/MClient.dart';
import 'Services/Aidoku/AidokuExtensions.dart';
import 'Services/Aniyomi/AniyomiAndroid/AniyomiExtensions.dart';
import 'Services/Aniyomi/AniyomiDesktop/AniyomiDesktopExtensions.dart';
import 'Services/CloudStream/CloudStreamAndroid/CloudStreamExtensions.dart';
import 'Services/CloudStream/CloudStreamDesktop/CloudStreamDesktopExtensions.dart';
import 'Services/IReader/IreaderAndroid/IReaderExtensions.dart';
import 'Services/IReader/IreaderDesktop/IReaderDesktopExtensions.dart';
import 'Services/Kotatsu/KotatsuAndroid/KotatsuExtensions.dart';
import 'Services/Kotatsu/KotatsuDesktop/KotatsuDesktopExtensions.dart';
import 'Services/Legado/LegadoExtensions.dart';
import 'Services/LnReader/LnReaderExtensions.dart';
import 'Services/Nuvio/NuvioExtensions.dart';
import 'Services/Seanime/SeanimeExtensions.dart';
import 'Services/Shosetsu/ShosetsuDesktopExtensions.dart';
import 'Services/Shosetsu/ShosetsuExtensions.dart';
import 'Services/Sora/SoraExtensions.dart';
import 'Services/Stremio/StremioExtensions.dart';
import 'Services/Tsundoku/TsundokuAndroid/TsundokuExtensions.dart';
import 'Services/Tsundoku/TsundokuDesktop/TsundokuDesktopExtensions.dart';
import 'Settings/KvStore.dart';

class ExtensionManager extends GetxController {
  final List<Extension> managers = [];

  final current = <ItemType, Extension>{}.obs;

  final Map<Type, SourceMethods Function(Source)> _factories = {};

  Extension operator [](ItemType type) => current[type]!;

  static bool get _jvmBackends =>
      Platform.isWindows ||
      Platform.isLinux ||
      Platform.isMacOS ||
      Platform.isIOS;

  List<Extension Function()> get _extensionFactories => [
    SoraExtensions.new,
    LnReaderExtensions.new,
    LegadoExtensions.new,
    AidokuExtensions.new,
    StremioExtensions.new,
    NuvioExtensions.new,
    SeanimeExtensions.new,
    if (Platform.isAndroid) AniyomiExtensions.new,
    if (Platform.isAndroid) CloudStreamExtensions.new,
    if (Platform.isAndroid) IReaderExtensions.new,
    if (Platform.isAndroid) TsundokuExtensions.new,
    if (Platform.isAndroid) KotatsuExtensions.new,
    if (Platform.isAndroid) ShosetsuExtensions.new,
    if (_jvmBackends) AniyomiDesktopExtensions.new,
    if (_jvmBackends) CloudStreamDesktopExtensions.new,
    if (_jvmBackends) IReaderDesktopExtensions.new,
    if (_jvmBackends) TsundokuDesktopExtensions.new,
    if (_jvmBackends) KotatsuDesktopExtensions.new,
    if (_jvmBackends) ShosetsuDesktopExtensions.new,
  ];

  List<Extension> get _extensionManagers => [
    for (final create in _extensionFactories) ?_tryCreate(create),
  ];

  Extension? _tryCreate(Extension Function() create) {
    try {
      return create();
    } catch (e, s) {
      Logger.log('Failed to construct an extension manager: $e\n$s');
      return null;
    }
  }

  @override
  void onInit() {
    super.onInit();

    managers.addAll(_extensionManagers);

    for (final ext in managers) {
      _factories[ext.sourceMethodFactories.$1] = ext.sourceMethodFactories.$2;
    }

    for (final type in ItemType.values) {
      current[type] = _resolveManager(type, getVal("${type.name}Manager"));
    }

    _forEachCurrent((extension, type) {
      return extension.initializeInstalled(type);
    });
  }

  Future<void> _forEachCurrent(
    Future<void> Function(Extension extension, ItemType type) action,
  ) async {
    await Future.wait(
      current.entries.map((entry) => action(entry.value, entry.key)),
    );
  }

  void initializeAvailable() {
    _forEachCurrent((extension, type) {
      return extension.initializeAvailable(type);
    });
  }

  Future<String?> switchManager(ItemType type, String id) async {
    final next = _findById(id);

    if (next == null) return null;
    if (!next.supports(type)) return null;
    if (current[type]! == next) return null;

    current[type] = next;

    setVal("${type.name}Manager", id);
    Logger.log('Default ${type.name} extension service is now ${next.name}');

    final ready = await next.ensureInitialized();
    if (!ready && next.isFailed) return next.initError ?? 'Failed to start';

    unawaited(CloudflareSolver.quietly(() => next.initializeInstalled(type)));
    unawaited(CloudflareSolver.quietly(() => next.initializeAvailable(type)));
    return null;
  }

  Extension _resolveManager(ItemType type, String? id) {
    final saved = _findById(id);

    if (saved != null && saved.supports(type)) {
      return saved;
    }

    return managers.firstWhere(
      (e) => e.supports(type),
      orElse: () => throw StateError(
        'No registered Extension manager supports $type on '
        '${Platform.operatingSystem}',
      ),
    );
  }

  @override
  void dispose() {
    for (final manager in managers) {
      manager.dispose();
    }
    super.dispose();
  }

  /// Schemes of links that can add a repository of any backend.
  static const repoSchemes = {'dar', 'anymex', 'sugoireads'};

  static final _client = MClient.init();

  /// Whether [uri] is a link that adds a repository.
  bool isRepoLink(Uri uri) => repoSchemes.contains(uri.scheme)
      ? uri.host == 'add-repo'
      : managers.any((m) => m.schemes.contains(uri.scheme));

  /// Adds the repository [uri] links to, to the backend whose scheme it has or
  /// else the one that reads the repository. Fails with a message for the user.
  Future<void> addRepoFromLink(Uri uri) async {
    if (!repoSchemes.contains(uri.scheme)) {
      return managers
          .firstWhere((m) => m.schemes.contains(uri.scheme))
          .handleSchemes(uri);
    }
    final query = uri.queryParameters;
    final linked = {
      ItemType.anime: query['repo_url'] ?? query['url'] ?? query['anime_url'],
      ItemType.manga: query['manga_url'],
      ItemType.novel: query['novel_url'],
    };
    Object failure = const RepoException('This link has no repository in it.');
    var added = false;
    for (final MapEntry(key: type, value: link) in linked.entries) {
      if (link == null || link.isEmpty) continue;
      try {
        await _addAnyRepo(link, type);
        added = true;
      } catch (e) {
        failure = e;
      }
    }
    if (!added) throw failure;
  }

  Future<void> _addAnyRepo(String link, ItemType type) async {
    final url = normalizeRepoUrl(link);
    final response = await _client.get(Uri.parse(url));
    if (response.statusCode != 200) {
      throw RepoException(
        'The repository returned an error (HTTP ${response.statusCode}).',
      );
    }
    final format = detectRepoFormat(response.bodyBytes, url: url);
    final reader = managers.where(
      (m) => m.supports(type) && m.repoFormats.contains(format),
    );
    if (reader.isEmpty) {
      throw const RepoException(
        'No extension manager can read this repository.',
      );
    }
    await reader.first.addRepo(url, type).drain<void>();
  }

  T? find<T extends Extension>() {
    for (final manager in managers) {
      if (manager is T) {
        return manager;
      }
    }
    return null;
  }

  T get<T extends Extension>() {
    final result = find<T>();

    if (result == null) {
      throw Exception(
        'Extension manager of type $T not registered\n'
        'Perhaps $T is not supported on ${Platform.operatingSystem}?',
      );
    }

    return result;
  }

  Extension? _findById(String? id) {
    if (id == null) return null;

    for (final manager in managers) {
      if (manager.id == id) {
        return manager;
      }
    }

    return null;
  }

  SourceMethods createSourceMethods(Source source) {
    final factory = _factories[source.runtimeType];

    if (factory == null) {
      throw Exception("No SourceMethods registered for ${source.runtimeType}");
    }

    return factory(source);
  }
}

extension SourceExecution on Source {
  SourceMethods get methods {
    if (this is SourceMethods) {
      return this as SourceMethods;
    }

    return Get.find<ExtensionManager>().createSourceMethods(this);
  }
}
