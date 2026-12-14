import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/core/engine.dart';
import 'package:neighbor_send/core/store.dart';

void main() {
  late Directory root;
  late NeighborEngine engine;
  late HttpClient client;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('neighbor-web-');
    final store = AppStore(Directory('${root.path}/state'));
    await store.load('${root.path}/receive');
    engine = NeighborEngine(store, port: 0, discoveryEnabled: false);
    await engine.start();
    client = HttpClient()..findProxy = (_) => 'DIRECT';
  });
  tearDown(() async {
    client.close(force: true);
    await engine.stop();
    await engine.store.save();
    await engine.events.close();
    await root.delete(recursive: true);
  });
  Future<(int, List<int>)> call(
    String path, {
    String method = 'GET',
    Object? body,
    bool auth = true,
    String? origin,
  }) async {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${engine.actualPort}/web$path'),
    );
    request.persistentConnection = false;
    if (auth && engine.web.token != null) {
      request.headers.set('X-Neighbor-Key', engine.web.token!);
    }
    if (origin != null) request.headers.set('Origin', origin);
    if (body is List<int>) {
      request.contentLength = body.length;
      request.add(body);
    } else if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    return (
      response.statusCode,
      await response.fold<List<int>>([], (a, b) => a..addAll(b)),
    );
  }

  Map<String, dynamic> data((int, List<int>) result) =>
      jsonDecode(utf8.decode(result.$2)) as Map<String, dynamic>;
  String query(Map<String, dynamic> session) =>
      '?session=${session['session']}&token=${session['token']}';

  test(
    'only explicit files are exposed; token, origin, traversal and revocation enforced',
    () async {
      final bytes = List<int>.generate(1048576, (i) => i % 251);
      final file = await File('${root.path}/原图.bin').writeAsBytes(bytes);
      await File('${root.path}/private.txt').writeAsString('not shared');
      engine.startWebShare([file]);
      expect((await call('', auth: false)).$1, 200);
      expect((await call('/files', auth: false)).$1, 403);
      expect((await call('/files', origin: 'http://evil.example')).$1, 403);
      final listing = data(await call('/files'))['files'] as List;
      expect(listing.length, 1);
      expect(listing.single['name'], '原图.bin');
      final download = await call('/download?id=0');
      expect(download.$1, 200);
      expect(download.$2, bytes);
      expect((await call('/download?id=../private.txt')).$1, 404);
      final key = engine.web.token!;
      engine.stopWebShare();
      expect((await call('/download?id=0&key=$key', auth: false)).$1, 403);
      engine.startWebShare([]);
      expect((await call('/download?id=0&key=$key', auth: false)).$1, 403);
      engine.web.expires = DateTime.now().subtract(const Duration(seconds: 1));
      expect((await call('/files')).$1, 403);
    },
  );
  test(
    'browser uploads require consent and preserve original bytes and safe names',
    () async {
      engine.startWebShare([]);
      final bytes = List<int>.generate(2097152, (i) => i % 239);
      final prepared = data(
        await call(
          '/prepare',
          method: 'POST',
          body: {
            'files': [
              {'name': '../../原图.bin', 'size': bytes.length},
              {'name': '空.txt', 'size': 0},
            ],
          },
        ),
      );
      final q = query(prepared);
      final ids = prepared['files'] as List;
      expect(
        (await call(
          '/upload$q&file=${ids[0]}',
          method: 'POST',
          body: <int>[],
        )).$1,
        409,
      );
      await engine.accept();
      expect(
        (await call(
          '/upload$q&file=${ids[0]}',
          method: 'POST',
          body: bytes,
        )).$1,
        200,
      );
      expect(
        (await call(
          '/upload$q&file=${ids[1]}',
          method: 'POST',
          body: <int>[],
        )).$1,
        200,
      );
      expect(engine.active!.status, '已完成');
      expect(engine.active!.sourceHashVerified, isFalse);
      expect(await File('${root.path}/receive/原图.bin').readAsBytes(), bytes);
      expect(await File('${root.path}/receive/空.txt').length(), 0);
      expect(engine.active!.completed, 2);
    },
  );
  test(
    'rejection, overflow and ended sharing do not save partial uploads',
    () async {
      engine.startWebShare([]);
      var prepared = data(
        await call(
          '/prepare',
          method: 'POST',
          body: {
            'files': [
              {'name': 'x.bin', 'size': 1},
            ],
          },
        ),
      );
      engine.reject();
      expect(
        (await call(
          '/upload${query(prepared)}&file=${prepared['files'][0]}',
          method: 'POST',
          body: [1],
        )).$1,
        409,
      );
      prepared = data(
        await call(
          '/prepare',
          method: 'POST',
          body: {
            'files': [
              {'name': 'x.bin', 'size': 1},
            ],
          },
        ),
      );
      await engine.accept();
      try {
        expect(
          (await call(
            '/upload${query(prepared)}&file=${prepared['files'][0]}',
            method: 'POST',
            body: [1, 2],
          )).$1,
          422,
        );
      } on HttpException {
        // Windows can reset an oversized request before delivering the error
        // header. The required outcome remains rejection and no saved file.
      }
      while (engine.active!.writing) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(engine.active!.status, '失败');
      expect(engine.active!.error, '文件大小超过声明值');
      expect(await Directory('${root.path}/receive').list().length, 0);
      engine.stopWebShare();
      expect(
        (await call('/prepare', method: 'POST', body: {'files': []})).$1,
        403,
      );
    },
  );
}
