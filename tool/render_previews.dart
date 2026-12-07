// Optional rendering tool, not an installation or physical-device test.
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/core/engine.dart';
import 'package:neighbor_send/core/models.dart';
import 'package:neighbor_send/core/store.dart';
import 'package:neighbor_send/main.dart';

void main() {
  testWidgets('render desktop and mobile preview images', (tester) async {
    await tester.runAsync(() async {
      final font = File('/System/Library/Fonts/STHeiti Light.ttc');
      final loader = FontLoader('PreviewChinese');
      loader.addFont(
        Future.value(ByteData.sublistView(await font.readAsBytes())),
      );
      await loader.load();
      final icons = FontLoader('MaterialIcons');
      icons.addFont(
        Future.value(
          ByteData.sublistView(
            await File(
              '../.tooling/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
            ).readAsBytes(),
          ),
        ),
      );
      await icons.load();
    });
    final store = AppStore(Directory('/tmp/neighbor-preview'));
    store.settings = {
      'id': 'preview',
      'name': '我的电脑',
      'receivePath': '/Downloads/邻传接收',
    };
    final engine = NeighborEngine(store, discoveryEnabled: false)
      ..running = true;
    engine.peers['phone'] = Peer(
      id: 'phone',
      name: '我的安卓手机',
      host: '192.168.1.12',
      port: 53318,
      kind: 'mobile',
    );
    engine.peers['pc'] = Peer(
      id: 'pc',
      name: '我的 Mac',
      host: '192.168.1.15',
      port: 53318,
      kind: 'desktop',
    );
    final dir = Directory('docs/previews')..createSync(recursive: true);
    for (final entry in {
      'desktop': const Size(1280, 800),
      'phone': const Size(390, 844),
    }.entries) {
      tester.view.physicalSize = entry.value;
      tester.view.devicePixelRatio = 1;
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: NeighborApp(engine: engine, fontFamily: 'PreviewChinese'),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = (await tester.runAsync(() => boundary.toImage()))!;
      final bytes = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.png),
      );
      await tester.runAsync(() async {
        await File(
          '${dir.path}/${entry.key}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      });
      image.dispose();
      await tester.pumpWidget(const SizedBox());
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    await engine.events.close();
  });
}
