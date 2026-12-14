import 'dart:io';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/core/engine.dart';
import 'package:neighbor_send/core/models.dart';
import 'package:neighbor_send/core/store.dart';
import 'package:neighbor_send/core/security.dart';
import 'package:neighbor_send/main.dart';

void main() {
  for (final size in [
    const Size(1280, 800),
    const Size(390, 844),
    const Size(320, 640),
  ]) {
    testWidgets('navigation and transfer consent fit ${size.width}px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = AppStore(Directory('/tmp/neighbor-ui-test'));
      store.settings = {
        'id': 'test',
        'name': '我的电脑',
        'receivePath': '/tmp/邻传接收',
      };
      final engine = NeighborEngine(store, discoveryEnabled: false);
      engine.running = true;
      engine.addresses = ['192.168.1.10'];
      engine.peers['phone'] = Peer(
        id: 'phone',
        name: '我的安卓手机',
        host: '192.168.1.12',
        port: 53318,
        kind: 'mobile',
      );
      await tester.pumpWidget(NeighborApp(engine: engine));
      await tester.pumpAndSettle();
      expect(find.text('我的安卓手机'), findsOneWidget);
      expect(tester.takeException(), isNull);
      engine.pairing = Pairing(
        id: 'pair',
        capability: 'test',
        peer: engine.peers['phone']!,
        incoming: true,
        nonceA: 'a',
        nonceB: 'b',
        secret: 'secret',
        code: '123456',
      );
      engine.changed();
      await tester.pumpAndSettle();
      expect(find.text('123456'), findsOneWidget);
      expect(find.text('配对码相同，确认'), findsOneWidget);
      expect(tester.takeException(), isNull);
      engine.pairing = null;
      engine.changed();
      await tester.pumpAndSettle();
      await tester.tap(find.text('网页传输'));
      await tester.pumpAndSettle();
      expect(find.text('结束分享'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('结束分享'));
      await tester.pumpAndSettle();
      expect(engine.web.enabled, isFalse);
      await tester.tap(find.text('关闭窗口'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('传输记录').last);
      await tester.pumpAndSettle();
      expect(find.text('还没有传输记录'), findsOneWidget);
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      expect(find.text('设备名称'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // A new incoming request must be visible even from Settings.
      engine.active = Transfer(
        id: 'incoming',
        peerName: '同学的手机',
        incoming: true,
        files: [
          FileOffer(id: 'a', name: '实训报告.pdf', size: 2048, hash: '0' * 64),
        ],
      );
      engine.changed();
      await tester.pumpAndSettle();
      expect(find.text('接受文件'), findsOneWidget);
      expect(find.text('实训报告.pdf'), findsOneWidget);
      expect(tester.takeException(), isNull);
      engine.active!.status = '传输中';
      engine.active!.recordBytes(
        256,
        at: DateTime.now().subtract(const Duration(seconds: 3)),
      );
      engine.active!.recordBytes(256);
      engine.changed();
      await tester.pumpAndSettle();
      expect(find.textContaining('整批预计剩余'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await engine.events.close();
    });
  }
}
