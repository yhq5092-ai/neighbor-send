import 'dart:io';
import 'dart:math';
import 'package:path/path.dart' as p;

String newId() {
  final random = Random.secure();
  return List.generate(
    24,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String safeName(String name) {
  var value = name
      .replaceAll('\\', '/')
      .split('/')
      .last
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (value.isEmpty || value == '.' || value == '..') value = '未命名文件';
  if (RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
    caseSensitive: false,
  ).hasMatch(value)) {
    value = '_$value';
  }
  // Reserve room for collision suffixes and the destination directory.
  if (value.length > 120) {
    value =
        '${value.substring(0, 100)}${p.extension(value).substring(0, min(16, p.extension(value).length))}';
  }
  return value;
}

String uniquePath(Directory directory, String name) {
  final clean = safeName(name);
  var candidate = p.join(directory.path, clean);
  var number = 1;
  while (FileSystemEntity.typeSync(candidate) !=
      FileSystemEntityType.notFound) {
    candidate = p.join(
      directory.path,
      '${p.basenameWithoutExtension(clean)} (${number++})${p.extension(clean)}',
    );
  }
  return candidate;
}

String formatBytes(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var i = 0;
  while (value >= 1000 && i < units.length - 1) {
    value /= 1000;
    i++;
  }
  return '${value.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}

class Peer {
  Peer({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.kind,
    DateTime? seen,
  }) : seen = seen ?? DateTime.now();
  final String id, name, host, kind;
  final int port;
  DateTime seen;
  Uri uri(String route) =>
      Uri(scheme: 'http', host: host, port: port, path: '/neighbor/v1/$route');
}

class FileOffer {
  FileOffer({
    required this.id,
    required this.name,
    required this.size,
    required this.hash,
  });
  final String id, name, hash;
  final int size;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'size': size,
    'sha256': hash,
  };
  factory FileOffer.fromJson(Map<String, dynamic> data) {
    final id = data['id'];
    final name = data['name'];
    final size = data['size'];
    final hash = data['sha256'];
    if (id is! String ||
        !RegExp(r'^[a-f0-9]{48}$').hasMatch(id) ||
        name is! String ||
        name.isEmpty ||
        name.length > 1024 ||
        size is! int ||
        size < 0 ||
        hash is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      throw const FormatException('文件信息无效');
    }
    return FileOffer(id: id, name: safeName(name), size: size, hash: hash);
  }
}

class Transfer {
  Transfer({
    required this.id,
    required this.peerName,
    required this.incoming,
    required this.files,
    this.remoteAddress = '',
  });
  final String id, peerName, remoteAddress;
  final bool incoming;
  final List<FileOffer> files;
  String? resumeBatch;
  String token = newId();
  String status = '等待确认';
  String current = '';
  String? error;
  int bytes = 0;
  int resumedBytes = 0;
  int completed = 0;
  bool cancelled = false;
  bool writing = false;
  bool recorded = false;
  DateTime activity = DateTime.now();
  DateTime? started;
  Directory? directory;
  final List<String> paths = [];
  final Set<String> uploaded = {};
  int get total => files.fold(0, (sum, f) => sum + f.size);
  bool get terminal => ['已完成', '已拒绝', '已取消', '失败'].contains(status);
  double get progress =>
      total == 0 ? (status == '已完成' ? 1 : 0) : (bytes / total).clamp(0, 1);
  double get speed => started == null
      ? 0
      : (bytes - resumedBytes).clamp(0, total) /
            max(1, DateTime.now().difference(started!).inMilliseconds / 1000);
  Map<String, dynamic> record() => {
    'id': id,
    'peer': peerName,
    'incoming': incoming,
    'status': status,
    'time': DateTime.now().toIso8601String(),
    'count': files.length,
    'bytes': total,
    'paths': paths,
    'error': error,
  };
}
