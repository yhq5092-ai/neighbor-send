import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'models.dart';

class AppStore {
  AppStore(this.root);
  final Directory root;
  Map<String, dynamic> settings = {};
  List<Map<String, dynamic>> history = [];
  Future<void> _writes = Future.value();
  String? lastError;
  String get id => settings['id'] as String;
  String get name => settings['name'] as String;
  String get receivePath => settings['receivePath'] as String;

  Future<void> load(String defaultReceivePath) async {
    await root.create(recursive: true);
    try {
      final data = jsonDecode(
        await File(p.join(root.path, 'settings.json')).readAsString(),
      );
      if (data is Map<String, dynamic>) settings = data;
    } catch (_) {
      /* First launch or corrupt settings: use defaults. */
    }
    if (settings['id'] is! String) settings['id'] = newId();
    final generic = ['我的安卓手机', '我的 Mac', '我的电脑'];
    settings['autoName'] ??=
        settings['name'] is! String || generic.contains(settings['name']);
    if (settings['autoName'] == true) {
      final label = Platform.isAndroid ? '安卓手机' : Platform.localHostname;
      settings['name'] =
          '$label · ${id.substring(id.length - 6).toUpperCase()}';
    }
    if (settings['receivePath'] is! String) {
      settings['receivePath'] = defaultReceivePath;
    }
    try {
      final data =
          jsonDecode(
                await File(p.join(root.path, 'history.json')).readAsString(),
              )
              as List;
      history = data.whereType<Map<String, dynamic>>().take(200).toList();
    } catch (_) {
      history = [];
    }
    await save();
  }

  Future<void> save() {
    // Snapshot and serialize writes so rapid progress/record updates cannot race.
    final config = jsonEncode(settings);
    final records = jsonEncode(history.take(200).toList());
    _writes = _writes.then((_) async {
      try {
        for (final item in {'settings': config, 'history': records}.entries) {
          final temp = File(p.join(root.path, '${item.key}.tmp'));
          await temp.writeAsString(item.value, flush: true);
          await temp.rename(p.join(root.path, '${item.key}.json'));
        }
        lastError = null;
      } catch (e) {
        lastError = '设置或记录保存失败：$e';
      }
    });
    return _writes;
  }
}
