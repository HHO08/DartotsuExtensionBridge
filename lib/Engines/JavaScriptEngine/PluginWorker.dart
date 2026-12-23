import 'dart:async';
import 'dart:convert';
import 'dart:io' show sleep;
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:http/http.dart' as http;

import '../../Logger.dart';
import '../../Network/MClient.dart';

/// The environment a plugin runs in. See `tool/plugin_host`.
enum PluginKind { nuvio, seanime }

/// A JavaScript plugin with the browser-like environment of
/// `assets/js/plugin_host.js`, in its own QuickJS runtime on a background
/// isolate. The isolate starts with the first call and stops when idle.
class PluginRuntime {
  PluginRuntime._(this.kind, this.name, this.code, this.options);

  static final _runtimes = <String, PluginRuntime>{};

  /// The runtime for [id], started afresh when its [code] has changed.
  factory PluginRuntime.of(
    String id, {
    required PluginKind kind,
    required String name,
    required String code,
    Map<String, Object?> options = const {},
  }) {
    final known = _runtimes[id];
    if (known != null && known.code == code) return known;
    known?.stop();
    return _runtimes[id] = PluginRuntime._(kind, name, code, options);
  }

  /// Stops the runtime of a plugin that was removed.
  static void remove(String id) => _runtimes.remove(id)?.stop();

  static void stopAll(PluginKind kind) => _runtimes.removeWhere((_, runtime) {
    if (runtime.kind != kind) return false;
    runtime.stop();
    return true;
  });

  static const _idleAfter = Duration(minutes: 3);

  final PluginKind kind;
  final String name;
  final String code;
  final Map<String, Object?> options;

  Future<_PluginWorker>? _worker;
  Timer? _idle;
  int _running = 0;

  /// Runs [method] and returns its result, decoded from JSON. A call that
  /// takes longer than [timeout] stops the runtime.
  Future<Object?> call(
    String method,
    List<Object?> args, {
    Duration timeout = const Duration(seconds: 90),
  }) async {
    _idle?.cancel();
    _running++;
    try {
      final starting = _worker ??= _PluginWorker.spawn(this);
      final _PluginWorker worker;
      try {
        worker = await starting;
      } catch (_) {
        if (identical(_worker, starting)) _worker = null;
        rethrow;
      }
      return await worker
          .call(method, args)
          .timeout(
            timeout,
            onTimeout: () {
              stop();
              throw TimeoutException('$name took too long to answer', timeout);
            },
          );
    } finally {
      if (--_running == 0) _idle = Timer(_idleAfter, stop);
    }
  }

  void stop() {
    _idle?.cancel();
    final worker = _worker;
    _worker = null;
    worker?.then((w) => w.stop(), onError: (Object _) {});
  }
}

/// The main isolate's end: it does the plugin's requests, since the app's
/// network settings and cookies live here.
class _PluginWorker {
  _PluginWorker(this._name, this._isolate, this._send, this._inbox);

  final String _name;
  final Isolate _isolate;
  final SendPort _send;
  final ReceivePort _inbox;
  final _client = MClient.init(reqcopyWith: {'useDartHttpClient': true});
  final _pending = <int, Completer<Object?>>{};
  int _lastCall = 0;
  bool _stopped = false;

  static String? _hostScript;

  static Future<_PluginWorker> spawn(PluginRuntime plugin) async {
    final host = _hostScript ??= await rootBundle.loadString(
      'packages/dartotsu_extension_bridge/assets/js/plugin_host.js',
      cache: false,
    );
    final inbox = ReceivePort();
    final isolate = await Isolate.spawn(
      _runIsolate,
      inbox.sendPort,
      errorsAreFatal: false,
    );
    final messages = StreamIterator<Object?>(inbox);
    await messages.moveNext();
    final worker = _PluginWorker(
      plugin.name,
      isolate,
      messages.current as SendPort,
      inbox,
    );
    unawaited(worker._listen(messages));
    try {
      await worker._request('init', [
        host,
        plugin.kind.name,
        plugin.code,
        plugin.options,
      ]);
    } catch (_) {
      worker.stop();
      rethrow;
    }
    return worker;
  }

  Future<void> _listen(StreamIterator<Object?> messages) async {
    while (await messages.moveNext()) {
      switch (messages.current) {
        case ['result', final int id, final bool ok, final Object? value]:
          final call = _pending.remove(id);
          if (ok) {
            call?.complete(value);
          } else {
            call?.completeError(Exception('$value'));
          }
        case ['http', final int id, final Map request]:
          unawaited(_answer(id, request));
        case ['log', final String text]:
          Logger.log('[$_name] $text');
      }
    }
  }

  Future<void> _answer(int id, Map request) async {
    final reply = await pluginFetch(_client, request);
    if (!_stopped) _send.send(['httpReply', id, reply]);
  }

  Future<Object?> call(String method, List<Object?> args) =>
      _request('call', [method, args]);

  Future<Object?> _request(String kind, List<Object?> args) {
    if (_stopped) return Future.error(Exception('$_name was stopped'));
    final call = _pending[++_lastCall] = Completer<Object?>();
    _send.send([kind, _lastCall, ...args]);
    return call.future;
  }

  void stop() {
    if (_stopped) return;
    _stopped = true;
    for (final call in _pending.values) {
      call.completeError(Exception('$_name was stopped'));
    }
    _pending.clear();
    _inbox.close();
    _send.send(const ['stop']);
    // For a script that never gives control back.
    Timer(
      const Duration(seconds: 2),
      () => _isolate.kill(priority: Isolate.immediate),
    );
  }
}

const _maxBody = 24 * 1024 * 1024;
const _maxRedirects = 10;
const _redirects = {301, 302, 303, 307, 308};

/// Does a plugin's `fetch`: a request map from `src/fetch.js` in, the reply
/// it expects out. Redirects are followed here because plugins read the final
/// URL and cookies set along the way have to be sent on.
Future<Map<String, Object?>> pluginFetch(
  http.Client client,
  Map request,
) async {
  try {
    final seconds = ((request['timeout'] as num?) ?? 0) / 1000;
    return await _fetch(client, request).timeout(
      seconds > 0
          ? Duration(milliseconds: (seconds * 1000).round())
          : const Duration(seconds: 30),
    );
  } on TimeoutException {
    return {'error': 'timed out'};
  } catch (e) {
    return {'error': '$e'};
  }
}

Future<Map<String, Object?>> _fetch(http.Client client, Map request) async {
  final base64Body = request['base64'] as String?;
  final text = request['text'] as String?;
  var method = request['method'] as String;
  var body = base64Body != null
      ? base64Decode(base64Body)
      : text != null
      ? utf8.encode(text)
      : null;
  final headers = {
    for (final entry in (request['headers'] as Map).entries)
      // Set by the client, which only unpacks the encodings it asked for.
      if (!const {'accept-encoding', 'content-length'}.contains(entry.key))
        '${entry.key}': '${entry.value}',
  };
  var url = Uri.parse(request['url'] as String);
  final cookies = <String>[];

  for (var hop = 0; ; hop++) {
    final outgoing = http.Request(method, url)
      ..followRedirects = false
      ..headers.addAll(headers);
    if (body != null) outgoing.bodyBytes = body;
    final response = await client.send(outgoing);
    if (response.headers['set-cookie'] case final set?) cookies.add(set);

    final location = response.headers['location'];
    if (request['follow'] == true &&
        _redirects.contains(response.statusCode) &&
        location != null &&
        hop < _maxRedirects) {
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      final next = url.resolve(location);
      if (response.statusCode == 303 ||
          (response.statusCode < 303 && method == 'POST')) {
        if (method != 'HEAD') method = 'GET';
        body = null;
        headers.remove('content-type');
      }
      if (next.host != url.host) {
        headers
          ..remove('authorization')
          ..remove('host');
      }
      url = next;
      continue;
    }

    final bytes = <int>[];
    await for (final chunk in response.stream) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBody) {
        throw const FormatException('the reply is too large');
      }
    }
    String? decoded;
    try {
      decoded = utf8.decode(bytes);
    } on FormatException {
      decoded = null;
    }
    return {
      'status': response.statusCode,
      'reason': response.reasonPhrase ?? '',
      'url': '$url',
      'redirected': hop > 0,
      'headers': {
        for (final entry in response.headers.entries)
          entry.key.toLowerCase(): entry.value,
        if (cookies.isNotEmpty) 'set-cookie': cookies.join(', '),
      },
      'text': decoded ?? latin1.decode(bytes),
      if (decoded == null) 'base64': base64Encode(bytes),
    };
  }
}

/// The background isolate's end: the QuickJS runtime.
class _PluginIsolate {
  _PluginIsolate(this._main);

  final SendPort _main;
  final _random = Random.secure();
  QuickJsRuntime2? _runtime;

  void init(
    String host,
    String kind,
    String code,
    Map<Object?, Object?> options,
  ) {
    final runtime = _runtime = QuickJsRuntime2(
      stackSize: 4 * 1024 * 1024,
      timeout: 60000,
    );
    runtime.onMessage('hostLog', (dynamic args) {
      if (args[0] == 'log') return;
      final text = args[1] as String;
      _main.send([
        'log',
        text.length > 500 ? '${text.substring(0, 500)}…' : text,
      ]);
    });
    runtime.onMessage('hostRandom', (dynamic args) {
      return jsonEncode([
        for (var i = 0; i < (args[0] as num); i++) _random.nextInt(256),
      ]);
    });
    runtime.onMessage('hostSleep', (dynamic args) {
      sleep(Duration(milliseconds: (args[0] as num).toInt().clamp(0, 10000)));
    });
    runtime.onMessage('hostTimer', (dynamic args) {
      final id = args[0] as num;
      Timer(
        Duration(milliseconds: (args[1] as num).toInt()),
        () => _run('__host.fireTimer($id)'),
      );
    });
    runtime.onMessage('hostHttp', (dynamic args) {
      _main.send(['http', (args[0] as num).toInt(), args[1]]);
    });
    runtime.onMessage('hostResult', (dynamic args) {
      _main.send(['result', (args[0] as num).toInt(), args[1], args[2]]);
    });
    _run(host);
    _run(
      '__host.init(${jsonEncode(kind)}, ${jsonEncode(code)}, '
      '${jsonEncode(options)})',
    );
  }

  /// Evaluates [script], then the promise jobs it queued: QuickJS only runs
  /// those when asked.
  void _run(String script) {
    final runtime = _runtime;
    if (runtime == null) return;
    final result = runtime.evaluate(script);
    if (result.isError) throw Exception(result.stringResult);
    runtime.executePendingJob();
  }

  void handle(Object? message) {
    switch (message) {
      case [
        'init',
        final int id,
        final String host,
        final String kind,
        final String code,
        final Map options,
      ]:
        try {
          init(host, kind, code, options);
          _main.send(['result', id, true, null]);
        } catch (e) {
          _main.send(['result', id, false, _reason(e)]);
        }
      case ['call', final int id, final String method, final List args]:
        try {
          _run('__host.call($id, ${jsonEncode(method)}, ${jsonEncode(args)})');
        } catch (e) {
          _main.send(['result', id, false, _reason(e)]);
        }
      case ['httpReply', final int id, final Map reply]:
        _run('__host.httpReply($id, ${jsonEncode(reply)})');
      case ['stop']:
        final runtime = _runtime;
        _runtime = null;
        // flutter_qjs keeps a function of its own and prints it as a leak.
        runZoned(
          () => runtime?.dispose(),
          zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}),
        );
        Isolate.current.kill();
    }
  }

  static String _reason(Object error) =>
      '$error'.replaceFirst('Exception: ', '');
}

void _runIsolate(SendPort main) {
  final inbox = ReceivePort();
  main.send(inbox.sendPort);
  inbox.listen(_PluginIsolate(main).handle);
}
