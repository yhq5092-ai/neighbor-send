import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'pair_helpers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/core/engine.dart';
import 'package:neighbor_send/core/models.dart';
import 'package:neighbor_send/core/store.dart';
import 'package:path/path.dart' as p;

Future<void> waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not reached');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory root;
  late NeighborEngine a, b;
  late Peer target;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('neighbor-test-');
    Future<NeighborEngine> create(String name) async {
      final store = AppStore(Directory(p.join(root.path, name, 'state')));
      await store.load(p.join(root.path, name, 'receive'));
      store.settings['name'] = name;
      final engine = NeighborEngine(store, port: 0, discoveryEnabled: false);
      await engine.start();
      expect(engine.error, isNull);
      return engine;
    }

    a = await create('电脑');
    b = await create('手机');
    target = await a.connect('127.0.0.1', port: b.actualPort);
    await pairPeers(a, b, target);
  });
  tearDown(() async {
    await a.stop();
    await b.stop();
    await a.store.save();
    await b.store.save();
    await a.events.close();
    await b.events.close();
    await root.delete(recursive: true);
  });
  Future<File> file(String name, List<int> bytes) async {
    final result = File(p.join(root.path, name));
    await result.writeAsBytes(bytes);
    return result;
  }

  Future<void> acceptedSend(
    NeighborEngine sender,
    NeighborEngine receiver,
    Peer peer,
    List<File> files,
  ) async {
    await pairPeers(sender, receiver, peer);
    final sending = sender.send(peer, files);
    await waitFor(() => receiver.active?.status == '等待确认');
    await receiver.accept();
    await sending;
    expect(sender.active!.error, isNull);
    expect(sender.active!.status, '已完成');
    expect(receiver.active!.status, '已完成');
  }

  test(
    'bidirectional real HTTP transfer, Chinese names and zero-byte file',
    () async {
      final text = await file('中文 空格.txt', utf8.encode('邻传完整性测试\nhello'));
      final empty = await file('空文件.bin', []);
      await acceptedSend(a, b, target, [text, empty]);
      expect(
        await File(b.active!.paths.first).readAsBytes(),
        await text.readAsBytes(),
      );
      expect(await File(b.active!.paths.last).length(), 0);
      final reverse = await b.connect('127.0.0.1', port: a.actualPort);
      await acceptedSend(b, a, reverse, [File(b.active!.paths.first)]);
      expect(
        await File(a.active!.paths.first).readAsString(),
        await text.readAsString(),
      );
      expect(a.store.history.length, 2);
    },
  );

  test(
    'one manual connection registers both peers and enables reverse send',
    () async {
      expect(b.peers[a.store.id]?.port, a.actualPort);
      expect(b.peers[a.store.id]?.host, '127.0.0.1');
      final source = await file('reverse-without-IP.txt', utf8.encode('只连接一次'));
      await acceptedSend(b, a, b.peers[a.store.id]!, [source]);
      expect(await File(a.active!.paths.single).readAsString(), '只连接一次');
    },
  );

  test(
    'unicast discovery finds and registers peers with UDP disabled',
    () async {
      a.peers.clear();
      b.peers.clear();
      await a.discoverLocal(hosts: ['127.0.0.1'], port: b.actualPort);
      expect(a.peers[b.store.id]?.port, b.actualPort);
      expect(b.peers[a.store.id]?.port, a.actualPort);
      await acceptedSend(b, a, b.peers[a.store.id]!, [
        await file('fallback.txt', [7]),
      ]);
    },
  );

  test(
    'LAN UDP announcements discover both peers without manual addresses',
    () async {
      await a.stop();
      await b.stop();
      final reservation = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
      );
      final discoveryPort = reservation.port;
      reservation.close();
      a = NeighborEngine(
        a.store,
        port: 0,
        discoveryPort: discoveryPort,
        subnetDiscoveryEnabled: false,
      );
      b = NeighborEngine(
        b.store,
        port: 0,
        discoveryPort: discoveryPort,
        subnetDiscoveryEnabled: false,
      );
      await a.start();
      await b.start();
      expect(a.error, isNull);
      expect(b.error, isNull);
      await waitFor(
        () =>
            a.peers.containsKey(b.store.id) && b.peers.containsKey(a.store.id),
      );
      expect(a.peers[b.store.id]!.port, b.actualPort);
      expect(b.peers[a.store.id]!.port, a.actualPort);
    },
  );

  test(
    'collision preserves existing files and history survives reload',
    () async {
      final source = await file('report.pdf', [1, 2, 3]);
      await acceptedSend(a, b, target, [source]);
      await source.writeAsBytes([4, 5]);
      await acceptedSend(a, b, target, [source]);
      expect(p.basename(b.active!.paths.single), 'report (1).pdf');
      expect(
        await File(p.join(b.store.receivePath, 'report.pdf')).readAsBytes(),
        [1, 2, 3],
      );
      await b.store.save();
      final restored = AppStore(b.store.root);
      await restored.load('unused');
      expect(restored.history.length, 2);
      expect(restored.id, b.store.id);
      expect(restored.receivePath, b.store.receivePath);
    },
  );

  test(
    'receiver rejection does not create files; next transfer succeeds',
    () async {
      final source = await file('declined.txt', [10]);
      final sending = a.send(target, [source]);
      await waitFor(() => b.active?.status == '等待确认');
      b.reject();
      await sending;
      expect(a.active!.status, '已拒绝');
      expect(b.active!.paths, isEmpty);
      expect(await Directory(b.store.receivePath).exists(), isFalse);
      await acceptedSend(a, b, target, [source]);
    },
  );

  test('sender cancellation closes pending consent on both sides', () async {
    final sending = a.send(target, [
      await file('cancel.txt', [1]),
    ]);
    await waitFor(() => b.active?.status == '等待确认');
    a.cancel();
    await sending;
    await waitFor(() => b.active!.terminal);
    expect(a.active!.status, '已取消');
    expect(b.active!.status, '已取消');
    expect(b.active!.paths, isEmpty);
  });

  Future<(HttpClient, Map<String, dynamic>)> prepareRaw({
    String? hash,
    int size = 3,
    String name = '../../unsafe.txt',
  }) async {
    final client = a.secureClient(target);
    final request = await client.postUrl(target.uri('prepare'));
    a.authorizeRequest(request, target);
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'sender': a.info,
        'files': [
          FileOffer(
            id: newId(),
            name: name,
            size: size,
            hash: hash ?? sha256.convert([1, 2, 3]).toString(),
          ).toJson(),
        ],
      }),
    );
    final response = await request.close();
    expect(response.statusCode, 200);
    final result =
        jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
    await b.accept();
    return (client, result);
  }

  Future<HttpClientResponse> upload(
    HttpClient client,
    Map<String, dynamic> auth,
    List<int> bytes, {
    bool wrongToken = false,
  }) async {
    final request = await client.postUrl(
      target
          .uri('upload')
          .replace(
            queryParameters: {
              'session': auth['session'],
              'token': wrongToken ? 'wrong' : auth['token'],
              'file': b.active!.files.first.id,
            },
          ),
    );
    a.authorizeRequest(request, target);
    request.add(bytes);
    return request.close();
  }

  test('invalid checksum fails without leaving any partial file', () async {
    final (client, auth) = await prepareRaw(hash: '0' * 64);
    try {
      final response = await upload(client, auth, [1, 2, 3]);
      expect(response.statusCode, 422);
      await response.drain<void>();
      await waitFor(() => !b.active!.writing);
      expect(b.active!.status, '失败');
      expect(await Directory(b.store.receivePath).list().toList(), isEmpty);
    } finally {
      client.close(force: true);
    }
  });

  test(
    'token required and traversal filename is confined to receive directory',
    () async {
      final (client, auth) = await prepareRaw();
      try {
        final denied = await upload(client, auth, [1, 2, 3], wrongToken: true);
        expect(denied.statusCode, 403);
        await denied.drain<void>();
        final response = await upload(client, auth, [1, 2, 3]);
        expect(response.statusCode, 200);
        await response.drain<void>();
        expect(p.dirname(b.active!.paths.single), b.store.receivePath);
        expect(p.basename(b.active!.paths.single), 'unsafe.txt');
      } finally {
        client.close(force: true);
      }
    },
  );

  test('declared size overflow fails and removes temporary file', () async {
    final (client, auth) = await prepareRaw(size: 1);
    try {
      try {
        final response = await upload(client, auth, [1, 2, 3]);
        expect(response.statusCode, 422);
        await response.drain<void>();
      } on HttpException {
        // Windows may close the connection when the server cancels an
        // oversized request stream, before its rejection header is delivered.
      }
      await waitFor(() => !b.active!.writing);
      expect(b.active!.status, '失败');
      expect(b.active!.error, '文件大小超过声明值');
      expect(await Directory(b.store.receivePath).list().toList(), isEmpty);
    } finally {
      client.close(force: true);
    }
  });

  test(
    'busy receiver rejects second batch without replacing first session',
    () async {
      final (client, _) = await prepareRaw();
      final id = b.active!.id;
      try {
        final source = await file('busy.txt', [1]);
        await a.send(target, [source]);
        expect(a.active!.status, '失败');
        expect(b.active!.id, id);
        expect(b.active!.status, '传输中');
      } finally {
        client.close(force: true);
      }
    },
  );

  test('multi-megabyte binary file is transferred and verified', () async {
    final source = await file(
      'binary.zip',
      List<int>.generate(8 * 1024 * 1024, (i) => i % 251),
    );
    await acceptedSend(a, b, target, [source]);
    final result = File(b.active!.paths.single);
    expect(
      await sha256.bind(result.openRead()).first,
      await sha256.bind(source.openRead()).first,
    );
  });

  test('pending request expires and accepted idle request expires', () async {
    await b.stop();
    b = NeighborEngine(
      b.store,
      port: 0,
      discoveryEnabled: false,
      confirmationTimeout: const Duration(seconds: 1),
      idleTimeout: const Duration(seconds: 1),
    );
    await b.start();
    target = await a.connect('127.0.0.1', port: b.actualPort);
    final sending = a.send(target, [
      await file('timeout.txt', [1]),
    ]);
    await sending;
    expect(a.active!.status, '失败');
    expect(b.active!.status, '失败');
    final (client, _) = await prepareRaw();
    try {
      await waitFor(() => b.active!.terminal);
      expect(b.active!.status, '失败');
    } finally {
      client.close(force: true);
    }
  });

  test('unwritable receive destination fails before upload', () async {
    final blocked = await file('not-a-directory', [1]);
    b.store.settings['receivePath'] = blocked.path;
    final sending = a.send(target, [
      await file('cannot-save.txt', [2]),
    ]);
    await waitFor(() => b.active?.status == '等待确认');
    await b.accept();
    await sending;
    expect(a.active!.status, '失败');
    expect(b.active!.status, '失败');
    expect(b.active!.error, contains('接收目录不可写'));
  });

  test('interrupted upload fails and removes partial data', () async {
    final (client, auth) = await prepareRaw(size: 1000);
    final socket = await secureSocket(a, b);
    try {
      final uri = target
          .uri('upload')
          .replace(
            queryParameters: {
              'session': auth['session'],
              'token': auth['token'],
              'file': b.active!.files.first.id,
            },
          );
      socket.write(
        'POST ${uri.path}?${uri.query} HTTP/1.1\r\nHost: 127.0.0.1\r\n${secureHeaders(a, b)}Content-Length: 1000\r\nConnection: close\r\n\r\n',
      );
      socket.add([1, 2, 3]);
      await socket.flush();
      await waitFor(() => b.active!.writing && b.active!.bytes > 0);
      socket.destroy();
      await waitFor(() => b.active!.terminal && !b.active!.writing);
      expect(b.active!.status, '失败');
      expect(await Directory(b.store.receivePath).list().toList(), isEmpty);
    } finally {
      socket.destroy();
      client.close(force: true);
    }
  });

  test('rejection remains queryable while a new batch is accepted', () async {
    final sending = a.send(target, [
      await file('first.txt', [1]),
    ]);
    await waitFor(() => b.active?.status == '等待确认');
    b.reject();
    final (client, _) = await prepareRaw();
    try {
      await sending;
      expect(a.active!.status, '已拒绝');
      expect(b.active!.status, '传输中');
    } finally {
      client.close(force: true);
    }
  });

  test(
    'three local clients route files across all six directed links',
    () async {
      a.store.settings['name'] = 'Windows';
      b.store.settings['name'] = 'Android';
      final macStore = AppStore(Directory(p.join(root.path, 'mac', 'state')));
      await macStore.load(p.join(root.path, 'mac', 'receive'));
      macStore.settings['name'] = 'Mac';
      final mac = NeighborEngine(macStore, port: 0, discoveryEnabled: false);
      await mac.start();
      expect(mac.running, isTrue);
      try {
        final clients = [a, b, mac];
        for (var from = 0; from < clients.length; from++) {
          for (var to = 0; to < clients.length; to++) {
            if (from == to) continue;
            final sender = clients[from], receiver = clients[to];
            final peer = await sender.connect(
              '127.0.0.1',
              port: receiver.actualPort,
            );
            expect(peer.id, receiver.store.id);
            final content = '${sender.store.name} -> ${receiver.store.name}';
            final source = await file(
              'route-$from-$to.txt',
              utf8.encode(content),
            );
            await acceptedSend(sender, receiver, peer, [source]);
            expect(
              await File(receiver.active!.paths.single).readAsString(),
              content,
            );
          }
        }
        for (final client in clients) {
          expect(client.store.history.length, 4);
        }
      } finally {
        await mac.stop();
        await macStore.save();
        await mac.events.close();
      }
    },
  );

  for (final mode in [
    'partial',
    'corrupt',
    'complete',
    'receiver-cancel',
    'sender-cancel',
  ]) {
    test(
      'durable resume after real TCP interruption and both engine restarts: $mode',
      () async {
        final bytes = List<int>.generate(1024 * 1024, (i) => i % 239);
        final source = await file('原图.bin', bytes);
        // A failed production send persists the original batch identity and paths.
        final unavailable = Peer(
          id: b.store.id,
          name: b.store.name,
          host: '127.0.0.1',
          port: 1,
          securePort: 1,
          fingerprint: b.security.fingerprint,
          kind: 'desktop',
        );
        await a.send(unavailable, [source]);
        expect(a.pendingSend, isNotNull);
        final batch = a.pendingSend!['batch'];
        final offer = FileOffer(
          id: newId(),
          name: '原图.bin',
          size: bytes.length,
          hash: sha256.convert(bytes).toString(),
        );
        final client = a.secureClient(target);
        try {
          final prepare = await client.postUrl(target.uri('prepare'));
          a.authorizeRequest(prepare, target);
          prepare.headers.contentType = ContentType.json;
          prepare.write(
            jsonEncode({
              'sender': a.info,
              'resumeBatch': batch,
              'files': [offer.toJson()],
            }),
          );
          final response = await prepare.close();
          final auth =
              jsonDecode(await utf8.decoder.bind(response).join())
                  as Map<String, dynamic>;
          await b.accept();
          final uri = target
              .uri('upload')
              .replace(
                queryParameters: {
                  'session': auth['session'],
                  'token': auth['token'],
                  'file': offer.id,
                  'offset': '0',
                },
              );
          final socket = await secureSocket(a, b);
          socket.write(
            'POST ${uri.path}?${uri.query} HTTP/1.1\r\nHost: 127.0.0.1\r\n${secureHeaders(a, b)}Content-Length: ${bytes.length}\r\n\r\n',
          );
          final cutoff = mode == 'complete' ? bytes.length : 262144;
          socket.add(bytes.sublist(0, cutoff));
          await socket.flush();
          await waitFor(() => b.active!.bytes >= cutoff);
          if (mode == 'receiver-cancel') b.cancel();
          if (mode == 'sender-cancel') {
            final cancel = await client.postUrl(
              target
                  .uri('cancel')
                  .replace(
                    queryParameters: {
                      'session': auth['session'],
                      'token': auth['token'],
                    },
                  ),
            );
            a.authorizeRequest(cancel, target);
            cancel.headers.contentType = ContentType.json;
            cancel.write('{}');
            await (await cancel.close()).drain<void>();
          }
          socket.destroy();
          await waitFor(() => b.active!.terminal && !b.active!.writing);
          final key = b.resumeCache.key('${a.store.id}:$batch', 0);
          if (mode == 'complete') {
            expect(await b.resumeCache.receipt(key).exists(), isTrue);
          } else {
            expect(await b.resumeCache.part(key).length(), 262144);
            if (mode == 'corrupt') {
              await b.resumeCache
                  .part(key)
                  .writeAsBytes(List.filled(262144, 0));
            }
          }
          await a.stop();
          await b.stop();
          a = NeighborEngine(a.store, port: 0, discoveryEnabled: false);
          b = NeighborEngine(b.store, port: 0, discoveryEnabled: false);
          await a.start();
          await b.start();
          expect(a.pendingSend!['batch'], batch);
          target = await a.connect('127.0.0.1', port: b.actualPort);
          final continuation = a.retryPending();
          await waitFor(() => b.active?.status == '等待确认');
          await b.accept();
          await continuation;
          expect(a.active!.status, '已完成');
          expect(b.active!.status, '已完成');
          final reused = mode == 'corrupt' ? 0 : cutoff;
          expect(a.active!.resumedBytes, reused);
          expect(b.active!.resumedBytes, reused);
          expect(await File(b.active!.paths.single).readAsBytes(), bytes);
          expect(a.pendingSend, isNull);
          expect(await Directory(b.store.receivePath).list().length, 1);
          expect(await b.resumeCache.part(key).exists(), isFalse);
        } finally {
          client.close(force: true);
        }
      },
    );
  }

  test('unsafe Windows names are normalized and invalid offers rejected', () {
    expect(safeName(r'..\..\CON.txt'), '_CON.txt');
    expect(safeName('hello?.txt '), 'hello_.txt');
    expect(
      () => FileOffer.fromJson({
        'id': 'x',
        'name': 'x',
        'size': -1,
        'sha256': 'x',
      }),
      throwsFormatException,
    );
  });
}
