// Runs the production networking engine over real loopback HTTP sockets.
// Does not claim to exercise Windows/Android platform integration.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:neighbor_send/core/engine.dart';
import 'package:neighbor_send/core/store.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final mib = args.isEmpty ? 8 : int.parse(args.first);
  if (mib < 1 || mib > 2048) throw ArgumentError('MiB must be in 1..2048');
  final root = await Directory.systemTemp.createTemp('neighbor-smoke-');
  final engines = <NeighborEngine>[];
  try {
    for (final name in ['sender', 'receiver']) {
      final store = AppStore(Directory(p.join(root.path, name, 'state')));
      await store.load(p.join(root.path, name, 'files'));
      final engine = NeighborEngine(store, port: 0, discoveryEnabled: false);
      await engine.start();
      if (!engine.running) throw StateError(engine.error!);
      engines.add(engine);
    }
    final file = File(p.join(root.path, 'large-binary.bin'));
    final chunk = Uint8List.fromList(
      List<int>.generate(1024 * 1024, (i) => i % 251),
    );
    final sink = file.openWrite();
    for (var i = 0; i < mib; i++) {
      sink.add(chunk);
      await sink.flush();
    }
    await sink.close();
    final sender = engines[0], receiver = engines[1];
    final peer = await sender.connect('127.0.0.1', port: receiver.actualPort);
    final subscription = receiver.events.stream.listen((_) {
      if (receiver.active?.status == '等待确认') unawaited(receiver.accept());
    });
    final watch = Stopwatch()..start();
    await sender.send(peer, [file]);
    watch.stop();
    await subscription.cancel();
    if (sender.active?.status != '已完成' || receiver.active?.status != '已完成') {
      throw StateError(
        'Transfer failed: ${sender.active?.error} / ${receiver.active?.error}',
      );
    }
    final original = await sha256.bind(file.openRead()).first;
    final received = await sha256
        .bind(File(receiver.active!.paths.single).openRead())
        .first;
    if (original != received) throw StateError('Checksum mismatch');
    stdout.writeln(
      jsonEncode({
        'transport': 'real HTTP over loopback',
        'bytes': await file.length(),
        'elapsedMsIncludingChecksums': watch.elapsedMilliseconds,
        'sha256': received.toString(),
        'status': 'passed',
        'platform': Platform.operatingSystem,
      }),
    );
  } finally {
    for (final engine in engines) {
      await engine.stop();
      await engine.store.save();
      await engine.events.close();
    }
    await root.delete(recursive: true);
  }
}
