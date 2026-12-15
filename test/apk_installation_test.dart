import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/platform/apk_installation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> calls;
  var allowed = false;
  setUp(() {
    calls = [];
    allowed = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ApkInstallation.channel, (call) async {
          calls.add(call.method);
          return call.method == 'canInstall' ? allowed : null;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ApkInstallation.channel, null),
  );
  test('already authorized skips settings and consent prompt', () async {
    allowed = true;
    expect(
      await ApkInstallation.ensureAllowed(
        () async => throw StateError('Unexpected prompt'),
      ),
      isTrue,
    );
    expect(calls, ['canInstall']);
  });
  test(
    'declining permission never opens settings or permits installation',
    () async {
      expect(await ApkInstallation.ensureAllowed(() async => false), isFalse);
      expect(calls, ['canInstall']);
    },
  );
  test(
    'explicit consent opens settings but does not auto-install on return',
    () async {
      expect(await ApkInstallation.ensureAllowed(() async => true), isFalse);
      expect(calls, ['canInstall', 'openSettings']);
      allowed = true;
      expect(await ApkInstallation.ensureAllowed(() async => false), isTrue);
    },
  );
}
