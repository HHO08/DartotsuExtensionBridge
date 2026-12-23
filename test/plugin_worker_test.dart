import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartotsu_extension_bridge/Engines/JavaScriptEngine/PluginWorker.dart';
import 'package:dartotsu_extension_bridge/ExtensionBridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_community/isar.dart';

class _NoIsar extends Fake implements Isar {}

/// Runs plugins the way the app does: in QuickJS on another isolate, with
/// requests served by the main one.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late String base;

  setUpAll(() async {
    HttpOverrides.global = null;
    DartotsuExtensionBridge.context = BridgeContext(
      isar: _NoIsar(),
      getDirectory:
          ({subPath, useCustomPath = false, useSystemPath = false}) async =>
              null,
      onLog: (_, _) {},
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final key = utf8.decode(message!.buffer.asUint8List());
          final path = key.replaceFirst(
            'packages/dartotsu_extension_bridge/',
            '',
          );
          return ByteData.sublistView(await File(path).readAsBytes());
        });

    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/moved':
          response
            ..statusCode = 302
            ..headers.set('location', '/page')
            ..headers.add('set-cookie', 'a=1; Path=/');
        case '/page':
          response
            ..headers.contentType = ContentType.html
            ..write('<ul><li data-id="7">First</li><li>Second</li></ul>');
        case '/echo':
          response.write(
            jsonEncode({
              'method': request.method,
              'type': request.headers.value('x-kind'),
              'body': await utf8.decodeStream(request),
            }),
          );
        case '/bytes':
          response.add([0, 255, 128, 7]);
        case '/slow':
          await Future<void>.delayed(const Duration(seconds: 3));
      }
      await response.close();
    });
  });

  tearDownAll(() async {
    PluginKind.values.forEach(PluginRuntime.stopAll);
    await server.close(force: true);
  });

  PluginRuntime nuvio(String id, String body) => PluginRuntime.of(
    id,
    kind: PluginKind.nuvio,
    name: id,
    code:
        'async function getStreams(tmdbId, mediaType, season, episode) '
        '{ $body }\nmodule.exports = { getStreams };',
    options: {'id': id},
  );

  Future<Object?> streams(PluginRuntime runtime) => runtime.call('getStreams', [
    {'tmdbId': '1', 'mediaType': 'tv', 'season': 2, 'episode': 3},
    const <String, Object?>{},
    '',
  ]);

  test('a Nuvio scraper gets its arguments and fetches pages', () async {
    final result = await streams(
      nuvio('one', '''
        const cheerio = require('cheerio-without-node-native');
        const res = await fetch('$base/moved');
        const \$ = cheerio.load(await res.text());
        const echo = await (await fetch('$base/echo', {
          method: 'POST', headers: { 'X-Kind': 'k' }, body: 'héllo',
        })).json();
        return [{ url: res.url, name: \$('li').first().text(),
          title: [tmdbId, mediaType, season, episode].join(), echo }];
      '''),
    );
    expect(result, [
      {
        'url': '$base/page',
        'name': 'First',
        'title': '1,tv,2,3',
        'echo': {'method': 'POST', 'type': 'k', 'body': 'héllo'},
      },
    ]);
  });

  test('binary replies keep their bytes', () async {
    final result = await streams(
      nuvio('bytes', '''
        const res = await fetch('$base/bytes');
        return [...new Uint8Array(await res.arrayBuffer())];
      '''),
    );
    expect(result, [0, 255, 128, 7]);
  });

  test('timers run, and calls can overlap', () async {
    final runtime = nuvio('timers', '''
      await new Promise((done) => setTimeout(done, episode * 20));
      return [{ name: 'done' }];
    ''');
    final results = await Future.wait([streams(runtime), streams(runtime)]);
    expect(results, hasLength(2));
    expect((results.first as List).single, {'name': 'done'});
  });

  test('a Seanime extension in TypeScript', () async {
    final runtime = PluginRuntime.of(
      'sea',
      kind: PluginKind.seanime,
      name: 'sea',
      code:
          '''
class Provider {
  private api: string = '$base'
  getSettings(): Settings { return { episodeServers: ['A'], supportsDub: true } }
  async search(opts: SearchOptions): Promise<SearchResult[]> {
    const res = await fetch(`\${this.api}/page`)
    const doc = LoadDoc(res.text())
    return doc('li').map((i: number, el: any) => ({
      id: el.attr('data-id') ?? String(i),
      title: el.text() + \$getUserPreference('suffix'),
    }))
  }
}''',
      options: {'typescript': true},
    );
    expect(await runtime.call('getSettings', [const [], const {}]), {
      'episodeServers': ['A'],
      'supportsDub': true,
    });
    expect(
      await runtime.call('search', [
        [
          {'query': 'x', 'dub': false},
        ],
        {'suffix': '!'},
      ]),
      [
        {'id': '7', 'title': 'First!'},
        {'id': '1', 'title': 'Second!'},
      ],
    );
    expect(await runtime.call('findChapters', [const [], const {}]), isNull);
  });

  test('errors carry the reason, and the plugin stays usable', () async {
    final runtime = nuvio('fails', '''
      if (tmdbId === '1' && !globalThis.failed) {
        globalThis.failed = true;
        throw new Error('no such title');
      }
      return [];
    ''');
    await expectLater(
      streams(runtime),
      throwsA(
        isA<Exception>().having((e) => '$e', 'text', contains('no such title')),
      ),
    );
    expect(await streams(runtime), isEmpty);
  });

  test('a script that does not parse is reported', () async {
    final runtime = PluginRuntime.of(
      'broken',
      kind: PluginKind.nuvio,
      name: 'broken',
      code: 'function (',
    );
    await expectLater(streams(runtime), throwsException);
  });

  test('a call that takes too long is stopped', () async {
    final runtime = nuvio('slow', "await fetch('$base/slow'); return [];");
    await expectLater(
      runtime.call('getStreams', [
        const {'tmdbId': '1', 'mediaType': 'movie'},
        const {},
        '',
      ], timeout: const Duration(milliseconds: 500)),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('removing a plugin ends its calls', () async {
    final call = streams(
      nuvio('gone', "await fetch('$base/slow'); return [];"),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    PluginRuntime.remove('gone');
    await expectLater(call, throwsException);
  });
}
