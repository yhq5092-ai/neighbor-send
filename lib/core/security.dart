import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'models.dart';

Map<String, String> _generateIdentity() {
  final pair = CryptoUtils.generateEcKeyPair();
  final key = pair.privateKey as ECPrivateKey;
  final csr = X509Utils.generateEccCsrPem(
    {'CN': 'NeighborSend-${newId()}'},
    key,
    pair.publicKey as ECPublicKey,
  );
  return {
    'key': CryptoUtils.encodeEcPrivateKeyToPem(key),
    'certificate': X509Utils.generateSelfSignedCertificate(
      key,
      csr,
      3650,
      serialNumber: BigInt.parse(newId(), radix: 16).toString(),
    ),
  };
}

class SecurityIdentity {
  SecurityIdentity(this.root);
  final Directory root;
  late SecurityContext context;
  late String fingerprint;
  Map<String, dynamic> trusted = {};
  Future<void> _writes = Future.value();
  Future<void> load() async {
    await root.create(recursive: true);
    if (!Platform.isAndroid && !Platform.isWindows) {
      final result = await Process.run('chmod', ['700', root.path]);
      if (result.exitCode != 0) throw const FileSystemException('无法保护设备身份目录');
    }
    final file = File('${root.path}/identity.json');
    Map<String, dynamic> data;
    if (await file.exists()) {
      // Do not silently replace a damaged identity: that would reset device trust.
      data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } else {
      data = await Isolate.run(_generateIdentity);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(data), flush: true);
      await temp.rename(file.path);
    }
    if (!Platform.isAndroid && !Platform.isWindows) {
      final result = await Process.run('chmod', ['600', file.path]);
      if (result.exitCode != 0) throw const FileSystemException('无法保护设备私钥');
    }
    final pem = data['certificate'] as String;
    final der = base64.decode(
      pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''),
    );
    fingerprint = sha256.convert(der).toString();
    context = SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(utf8.encode(pem))
      ..usePrivateKeyBytes(utf8.encode(data['key'] as String));
    final trust = File('${root.path}/trusted.json');
    if (await trust.exists()) {
      trusted = jsonDecode(await trust.readAsString()) as Map<String, dynamic>;
    }
  }

  Future<void> save() {
    final snapshot = jsonEncode(trusted);
    _writes = _writes.catchError((_) {}).then((_) async {
      final temp = File('${root.path}/trusted.json.tmp');
      await temp.writeAsString(snapshot, flush: true);
      await temp.rename('${root.path}/trusted.json');
    });
    return _writes;
  }

  bool matches(Peer peer) =>
      peer.fingerprint != null &&
      trusted[peer.id]?['fingerprint'] == peer.fingerprint;
  HttpClient client(Peer peer, {bool pairing = false}) {
    final pin = pairing ? peer.fingerprint : trusted[peer.id]?['fingerprint'];
    if (pin == null ||
        peer.securePort == null ||
        (!pairing && !matches(peer))) {
      throw const HttpException('请先配对设备；身份变化时请重新核对');
    }
    return HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 8)
      ..badCertificateCallback = ((certificate, host, port) =>
          host == peer.host &&
          port == peer.securePort &&
          sha256.convert(certificate.der).toString() == pin);
  }

  void authorize(HttpRequest request) {
    final id = request.headers.value('X-Neighbor-Id');
    final secret = request.headers.value('X-Neighbor-Secret');
    final expected = trusted[id]?['incoming'];
    if (expected is! String ||
        secret == null ||
        !constantEqual(secret, expected)) {
      throw const HttpException('设备尚未配对或配对已撤销');
    }
  }

  void attach(HttpClientRequest request, Peer peer, String localId) {
    if (!matches(peer)) throw const HttpException('设备身份未确认，请先配对');
    request.headers.set('X-Neighbor-Id', localId);
    request.headers.set('X-Neighbor-Secret', trusted[peer.id]['outgoing']);
    request.followRedirects = false;
  }
}

bool constantEqual(String a, String b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return difference == 0;
}

class Pairing {
  Pairing({
    required this.id,
    required this.capability,
    required this.peer,
    required this.incoming,
    required this.nonceA,
    required this.nonceB,
    required this.secret,
    required this.code,
    this.remoteSecret,
    this.commitment = '',
  });
  final String id, capability, nonceB, secret, commitment;
  String nonceA, code;
  final Peer peer;
  final bool incoming;
  final String? remoteSecret;
  final DateTime expires = DateTime.now().add(const Duration(minutes: 2));
  bool localConfirmed = false, remoteConfirmed = false;
  String status = '等待核对';
  bool get pending => status == '等待核对' && DateTime.now().isBefore(expires);
  bool get active => pending || status == '正在保存';
}

String pairingCode(
  Map<String, dynamic> sender,
  Map<String, dynamic> receiver,
  String nonceA,
  String nonceB,
) {
  final bytes = sha256
      .convert(
        utf8.encode(
          jsonEncode([
            sender['id'],
            sender['fingerprint'],
            receiver['id'],
            receiver['fingerprint'],
            nonceA,
            nonceB,
          ]),
        ),
      )
      .bytes;
  final number =
      (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
  return (number % 1000000).toString().padLeft(6, '0');
}
