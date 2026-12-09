import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'models.dart';

/// Durable, content-addressed checkpoints. Remote names never become cache paths.
class ResumeCache {
  ResumeCache(this.root);
  final Directory root;
  String key(String batch, int index) =>
      sha256.convert(utf8.encode('$batch:$index')).toString();
  File part(String key) => File(p.join(root.path, '$key.part'));
  File receipt(String key) => File(p.join(root.path, '$key.json'));
  Future<Map<String, dynamic>> state(String key, FileOffer offer) async {
    await root.create(recursive: true);
    try {
      final data =
          jsonDecode(await receipt(key).readAsString()) as Map<String, dynamic>;
      final file = File(data['path'] as String);
      if (data['hash'] == offer.hash &&
          await file.exists() &&
          await file.length() == offer.size &&
          (await sha256.bind(file.openRead()).first).toString() == offer.hash) {
        return {
          'offset': offer.size,
          'prefix': offer.hash,
          'done': true,
          'path': file.path,
        };
      }
    } catch (_) {}
    final file = part(key);
    if (await file.exists() && await file.length() > offer.size) {
      await file.delete();
    }
    final size = await file.exists() ? await file.length() : 0;
    return {
      'offset': size,
      'prefix': size == 0
          ? sha256.convert([]).toString()
          : (await sha256.bind(file.openRead()).first).toString(),
      'done': false,
    };
  }

  Future<void> completed(String key, String path, String hash) async {
    final temp = File('${receipt(key).path}.tmp');
    await temp.writeAsString(
      jsonEncode({'path': path, 'hash': hash}),
      flush: true,
    );
    await temp.rename(receipt(key).path);
  }

  Future<void> reset(String key) async {
    for (final file in [part(key), receipt(key)]) {
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> expire() async {
    if (!await root.exists()) return;
    await for (final file in root.list()) {
      if (file is File &&
          DateTime.now().difference((await file.stat()).modified).inDays >= 7) {
        await file.delete();
      }
    }
  }
}
