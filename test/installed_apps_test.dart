// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/platform/installed_apps.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = InstalledAppSharing.channel;
  final entries = [
    {
      'package': 'example.one',
      'name': '普通应用',
      'version': '1.0',
      'bytes': 1024,
      'split': false,
      'readable': true,
    },
    {
      'package': 'example.split',
      'name': '分包应用',
      'version': '2.0',
      'bytes': 2048,
      'split': true,
      'readable': true,
    },
    {
      'package': 'example.blocked',
      'name': '不可读取应用',
      'version': '1',
      'bytes': 1,
      'split': false,
      'readable': false,
    },
  ];
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'list') return entries;
          if (call.method == 'prepare') {
            return {'path': '/app/files/original.apk'};
          }
          return null;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  test(
    'installed app bridge preserves package identity and exported path',
    () async {
      final apps = await InstalledAppSharing.list();
      expect(apps.length, 3);
      expect(apps[1].split, isTrue);
      expect(
        await InstalledAppSharing.prepare(apps.first),
        '/app/files/original.apk',
      );
    },
  );
  test(
    'invalid native export response does not become a selected file',
    () async {
      final app = (await InstalledAppSharing.list()).first;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => {'path': ''});
      await expectLater(
        InstalledAppSharing.prepare(app),
        throwsFormatException,
      );
    },
  );
  for (final width in [320.0, 390.0]) {
    testWidgets('app picker filters apps and enforces capacity at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            resizeToAvoidBottomInset: false,
            body: InstalledAppPicker(limit: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('普通应用'), findsOneWidget);
      expect(find.textContaining('完整分包 ZIP'), findsWidgets);
      final blocked = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile).last,
      );
      expect(blocked.onChanged, isNull);
      await tester.tap(find.text('普通应用'));
      await tester.pumpAndSettle();
      expect(find.text('添加所选应用（1/1）'), findsOneWidget);
      final split = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile).at(1),
      );
      expect(split.onChanged, isNull);
      await tester.enterText(find.byType(TextField), 'example.split');
      await tester.pumpAndSettle();
      expect(find.text('普通应用'), findsNothing);
      expect(find.text('分包应用'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
