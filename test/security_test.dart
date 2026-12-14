import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/core/engine.dart';
import 'package:neighbor_send/core/models.dart';
import 'package:neighbor_send/core/store.dart';
import 'pair_helpers.dart';

void main() {
  late Directory root;
  late NeighborEngine a, b;
  late Peer peer;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('neighbor-security-');
    Future<NeighborEngine> create(String name) async {
      final store = AppStore(Directory('${root.path}/$name'));
      await store.load('${root.path}/$name/receive');
      final engine = NeighborEngine(store, port: 0, discoveryEnabled: false);
      await engine.start();
      expect(engine.error, isNull);
      return engine;
    }

    a = await create('a');
    b = await create('b');
    peer = await a.connect('127.0.0.1', port: b.actualPort);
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
  Future<(int, Map<String, dynamic>)> rpc(
    String route,
    Map<String, dynamic> body, {
    bool auth = false,
    bool plain = false,
  }) async {
    final client = plain
        ? HttpClient()
        : a.security.client(peer, pairing: true);
    client.findProxy = (_) => 'DIRECT';
    try {
      final uri = plain
          ? Uri.parse('http://127.0.0.1:${b.actualPort}/neighbor/v1/$route')
          : peer.uri(route);
      final request = await client.postUrl(uri);
      if (auth) a.authorizeRequest(request, peer);
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
      final response = await request.close();
      return (
        response.statusCode,
        jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>,
      );
    } finally {
      client.close(force: true);
    }
  }

  test(
    'TLS identity and mutual pairing authorize encrypted native transfer',
    () async {
      expect(peer.uri('prepare').scheme, 'https');
      expect(a.isPaired(peer), isFalse);
      final pair = await a.requestPair(peer);
      expect(pair.code, b.pairing!.code);
      await b.confirmPairing();
      expect(a.isPaired(peer), isFalse);
      expect(b.security.trusted, isEmpty);
      await a.confirmPairing();
      await a.pollPairing();
      expect(a.isPaired(peer), isTrue);
      final file = await File(
        '${root.path}/original.txt',
      ).writeAsString('加密测试');
      final sending = a.send(peer, [file]);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (b.active?.status != '等待确认' && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(b.active?.status, '等待确认');
      await b.accept();
      await sending;
      expect(a.active!.status, '已完成');
      expect(await File(b.active!.paths.single).readAsString(), '加密测试');
    },
  );
  test(
    'plaintext downgrade and unpaired TLS cannot prepare transfers',
    () async {
      expect((await rpc('prepare', {}, plain: true)).$1, 426);
      expect((await rpc('prepare', {})).$1, 403);
      expect(b.active, isNull);
      final file = await File(
        '${root.path}/secret.txt',
      ).writeAsString('private');
      await expectLater(a.send(peer, [file]), throwsA(isA<HttpException>()));
      expect(a.pendingSend, isNull);
    },
  );
  test('certificate replacement is rejected before any file request', () async {
    await pairPeers(a, b, peer);
    final changed = Peer(
      id: peer.id,
      name: peer.name,
      host: peer.host,
      port: peer.port,
      kind: peer.kind,
      securePort: peer.securePort,
      fingerprint: '0' * 64,
    );
    expect(a.identityChanged(changed), isTrue);
    expect(() => a.secureClient(changed), throwsA(isA<HttpException>()));
    final client = a.security.client(changed, pairing: true);
    try {
      await expectLater(
        client.getUrl(changed.uri('info')),
        throwsA(isA<HandshakeException>()),
      );
    } finally {
      client.close(force: true);
    }
    expect(b.active, isNull);
  });
  test('one-sided approval and rejection never create trust', () async {
    await a.requestPair(peer);
    await a.confirmPairing();
    expect(a.security.trusted, isEmpty);
    expect(b.security.trusted, isEmpty);
    b.cancelPairing();
    await a.pollPairing();
    expect(a.pairing!.status, '已拒绝');
    expect(a.security.trusted, isEmpty);
    expect(b.security.trusted, isEmpty);
  });
  test(
    'identity and pairing survive restart; unpair revokes old credentials',
    () async {
      await pairPeers(a, b, peer);
      final fingerprint = b.security.fingerprint;
      final oldSecret = a.security.trusted[b.store.id]['outgoing'];
      await a.stop();
      await b.stop();
      await a.start();
      await b.start();
      peer = await a.connect('127.0.0.1', port: b.actualPort);
      expect(b.security.fingerprint, fingerprint);
      expect(a.isPaired(peer), isTrue);
      final cachedClient = a.secureClient(peer);
      await a.unpair(peer.id);
      expect(a.security.trusted, isEmpty);
      expect(b.security.trusted, isEmpty);
      try {
        final request = await cachedClient.postUrl(peer.uri('prepare'));
        request.headers.set('X-Neighbor-Id', a.store.id);
        request.headers.set('X-Neighbor-Secret', oldSecret);
        request.headers.contentType = ContentType.json;
        request.write('{}');
        final response = await request.close();
        expect(response.statusCode, 403);
        await response.drain<void>();
      } finally {
        cachedClient.close(force: true);
      }
    },
  );
  test(
    'pairing nonce commitment must be revealed correctly and only once',
    () async {
      final nonce = newId();
      final request = await rpc('pair/request', {
        'sender': a.info,
        'commitment': sha256.convert(utf8.encode(nonce)).toString(),
        'secret': newId(),
      });
      expect(request.$1, 200);
      final auth = {
        'id': request.$2['id'],
        'capability': request.$2['capability'],
      };
      expect(b.pairing!.code, isEmpty);
      expect((await rpc('pair/confirm', auth)).$1, 403);
      expect((await rpc('pair/reveal', {...auth, 'nonce': newId()})).$1, 403);
      expect(b.pairing!.code, isEmpty);
      expect(b.security.trusted, isEmpty);
      expect((await rpc('pair/reveal', {...auth, 'nonce': nonce})).$1, 200);
      expect(b.pairing!.code.length, 6);
      expect((await rpc('pair/reveal', {...auth, 'nonce': nonce})).$1, 403);
    },
  );
  test(
    'paired credentials cannot impersonate a different sender identity',
    () async {
      await pairPeers(a, b, peer);
      final response = await rpc('prepare', {
        'sender': {...a.info, 'id': newId()},
        'files': [],
      }, auth: true);
      expect(response.$1, 403);
      expect(b.active, isNull);
    },
  );
  test('failed trust persistence rolls back authorization', () async {
    await a.requestPair(peer);
    await a.confirmPairing();
    await Directory('${b.store.root.path}/security/trusted.json.tmp').create();
    await expectLater(b.confirmPairing(), throwsA(isA<FileSystemException>()));
    expect(b.security.trusted, isEmpty);
    expect(b.pairing!.status, '保存失败');
    await a.pollPairing();
    expect(a.security.trusted, isEmpty);
    expect(a.pairing!.status, '保存失败');
  });
  test(
    'automatic names distinguish devices and custom names persist',
    () async {
      expect(a.store.name, isNot(b.store.name));
      expect(
        a.store.name,
        contains(a.store.id.substring(a.store.id.length - 6).toUpperCase()),
      );
      a.store.settings['name'] = '余的手机';
      a.store.settings['autoName'] = false;
      await a.store.save();
      await a.store.load(a.store.receivePath);
      expect(a.store.name, '余的手机');
    },
  );
}
