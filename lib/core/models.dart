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
    this.securePort,
    this.fingerprint,
    DateTime? seen,
  }) : seen = seen ?? DateTime.now();
  final String id, name, host, kind;
  final int port;
  final int? securePort;
  final String? fingerprint;
  DateTime seen;
  Uri uri(String route) => Uri(
    scheme: securePort == null ? 'http' : 'https',
    host: host,
    port: securePort ?? port,
    path: '/neighbor/v1/$route',
  );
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
    this.peerId,
    this.sourceHashVerified = true,
  });
  final String id, peerName, remoteAddress;
  final String? peerId;
  final bool incoming;
  final bool sourceHashVerified;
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
  final List<(DateTime, int)> _samples = [];
  DateTime? _lastData, _trafficStarted;

  void recordBytes(int count, {DateTime? at}) {
    final now = at ?? DateTime.now();
    if (_lastData == null || now.difference(_lastData!).inSeconds >= 5) {
      _samples.clear();
      _trafficStarted = now;
      _samples.add((now, bytes - resumedBytes));
    }
    bytes += count;
    _lastData = now;
    if (now.difference(_samples.last.$1).inMilliseconds >= 200) {
      _samples.add((now, bytes - resumedBytes));
    }
    _prune(now);
  }

  void _prune(DateTime now) {
    final cutoff = now.subtract(const Duration(seconds: 8));
    while (_samples.length > 1 && _samples[1].$1.isBefore(cutoff)) {
      _samples.removeAt(0);
    }
  }

  double recentSpeed({DateTime? at}) {
    final now = at ?? DateTime.now();
    if (_lastData == null ||
        _samples.isEmpty ||
        now.difference(_lastData!).inSeconds >= 5) {
      return 0;
    }
    _prune(now);
    return max(0, bytes - resumedBytes - _samples.first.$2) /
        max(0.25, now.difference(_samples.first.$1).inMilliseconds / 1000);
  }

  double get speed => recentSpeed();

  Duration? remainingTime({DateTime? at}) {
    final now = at ?? DateTime.now();
    if (status != '传输中' ||
        bytes >= total ||
        _trafficStarted == null ||
        now.difference(_trafficStarted!).inSeconds < 2) {
      return null;
    }
    final rate = recentSpeed(at: now);
    if (rate <= 0) return null;
    return Duration(
      seconds: ((total - bytes) / rate).ceil().clamp(1, 315360000),
    );
  }

  String timeEstimateLabel({DateTime? at}) {
    final now = at ?? DateTime.now();
    if (terminal) return '';
    if (status == '校验中' || (status == '传输中' && bytes >= total)) {
      return '正在校验或等待接收回执，暂不预估时间';
    }
    if (status != '传输中') return '';
    if (_lastData != null && now.difference(_lastData!).inSeconds >= 5) {
      return '等待数据，网络恢复后更新剩余时间';
    }
    final remaining = remainingTime(at: now);
    if (remaining == null) return '正在估算整批剩余时间…';
    final seconds = remaining.inSeconds;
    final String text;
    if (seconds >= 86400) {
      text = '超过 24 小时';
    } else if (seconds >= 3600) {
      text = '${seconds ~/ 3600} 小时 ${seconds % 3600 ~/ 60} 分';
    } else if (seconds >= 60) {
      text = '${seconds ~/ 60} 分 ${seconds % 60} 秒';
    } else {
      text = '$seconds 秒';
    }
    return '整批预计剩余 $text（不含最终校验）';
  }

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
