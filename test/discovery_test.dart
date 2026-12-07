import 'package:flutter_test/flutter_test.dart';
import 'package:neighbor_send/core/discovery.dart';

void main() {
  test('fallback is bounded to local private IPv4 neighborhoods', () {
    final addresses = [
      '10.34.64.101',
      '10.34.64.102',
      '192.168.1.5',
      '172.16.1.9',
      '8.8.8.8',
      '127.0.0.1',
      '::1',
      '10.999.1.1',
    ];
    final candidates = localCandidates(addresses);
    expect(candidates.length, 254 * 3 - 4);
    expect(candidates, contains('10.34.64.200'));
    expect(candidates, isNot(contains('10.34.64.101')));
    expect(candidates.any((host) => host.startsWith('8.8.8.')), isFalse);
    expect(localBroadcasts(addresses), [
      '10.34.64.255',
      '192.168.1.255',
      '172.16.1.255',
    ]);
    expect(localPrefixes([for (var n = 0; n < 10; n++) '10.0.$n.1']).length, 4);
  });
}
