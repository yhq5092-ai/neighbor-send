import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/core/models.dart';

void main() {
  final start = DateTime(2026, 12, 9);
  Transfer create({int restored = 0}) =>
      Transfer(
          id: 'eta',
          peerName: 'phone',
          incoming: false,
          files: [
            FileOffer(
              id: 'f',
              name: 'large.bin',
              size: 10000000,
              hash: '0' * 64,
            ),
          ],
        )
        ..status = '传输中'
        ..bytes = restored
        ..resumedBytes = restored;
  test('ETA warms up and excludes restored bytes', () {
    final t = create(restored: 5000000);
    t.recordBytes(100000, at: start);
    expect(t.remainingTime(at: start), isNull);
    t.recordBytes(1900000, at: start.add(const Duration(seconds: 2)));
    expect(t.recentSpeed(at: start.add(const Duration(seconds: 2))), 1000000);
    expect(
      t.remainingTime(at: start.add(const Duration(seconds: 2))),
      const Duration(seconds: 3),
    );
    expect(
      t.timeEstimateLabel(at: start.add(const Duration(seconds: 2))),
      contains('3 秒'),
    );
  });
  test('stalls suppress ETA and reset measurement on new traffic', () {
    final t = create();
    t.recordBytes(1000000, at: start);
    t.recordBytes(1000000, at: start.add(const Duration(seconds: 2)));
    expect(t.remainingTime(at: start.add(const Duration(seconds: 8))), isNull);
    expect(
      t.timeEstimateLabel(at: start.add(const Duration(seconds: 8))),
      contains('等待数据'),
    );
    t.recordBytes(100, at: start.add(const Duration(seconds: 9)));
    expect(t.remainingTime(at: start.add(const Duration(seconds: 9))), isNull);
  });
  test(
    'recent slow traffic replaces burst and verification never shows zero ETA',
    () {
      final t = create();
      t.recordBytes(1000000, at: start);
      t.recordBytes(1000000, at: start.add(const Duration(seconds: 2)));
      for (var i = 3; i <= 15; i++) {
        t.recordBytes(10000, at: start.add(Duration(seconds: i)));
      }
      expect(
        t.recentSpeed(at: start.add(const Duration(seconds: 15))),
        closeTo(10000, 1),
      );
      t.status = '校验中';
      expect(
        t.remainingTime(at: start.add(const Duration(seconds: 15))),
        isNull,
      );
      expect(t.timeEstimateLabel(), contains('校验'));
      t.status = '已完成';
      expect(t.timeEstimateLabel(), isEmpty);
    },
  );
}
