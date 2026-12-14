import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:neighbor_send/core/engine.dart';
import 'package:neighbor_send/core/models.dart';

Future<void> pairPeers(NeighborEngine a, NeighborEngine b, Peer peer) async {
  if (a.isPaired(peer)) return;
  try {
    await a.requestPair(peer);
  } on HttpException catch (e) {
    if (!e.message.contains('频繁')) rethrow;
    await Future<void>.delayed(const Duration(seconds: 5));
    await a.requestPair(peer);
  }
  if (a.pairing!.code != b.pairing!.code) throw StateError('Pair codes differ');
  await a.confirmPairing();
  await b.confirmPairing();
  await a.pollPairing();
  if (!a.isPaired(peer)) throw StateError('Pair not confirmed');
}

Future<SecureSocket> secureSocket(NeighborEngine a, NeighborEngine b) =>
    SecureSocket.connect(
      '127.0.0.1',
      b.securePort,
      context: SecurityContext(withTrustedRoots: false),
      onBadCertificate: (certificate) =>
          sha256.convert(certificate.der).toString() == b.security.fingerprint,
    );
String secureHeaders(NeighborEngine a, NeighborEngine b) =>
    'X-Neighbor-Id: ${a.store.id}\r\nX-Neighbor-Secret: ${a.security.trusted[b.store.id]['outgoing']}\r\n';
