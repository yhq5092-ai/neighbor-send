// Keep compatibility with the existing Flutter material UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/models.dart';

class InstalledApp {
  InstalledApp.fromMap(Map<dynamic, dynamic> value)
    : package = value['package'] as String,
      name = value['name'] as String,
      version = value['version'] as String,
      bytes = value['bytes'] as int,
      split = value['split'] == true,
      readable = value['readable'] == true,
      icon = value['icon'] as Uint8List?;
  final String package, name, version;
  final int bytes;
  final bool split, readable;
  final Uint8List? icon;
}

class InstalledAppSharing {
  static const channel = MethodChannel('neighbor_send/apps');
  static Future<List<InstalledApp>> list() async {
    final values = await channel.invokeListMethod<dynamic>('list') ?? [];
    return values.map((v) => InstalledApp.fromMap(v as Map)).toList();
  }

  static Future<String> prepare(InstalledApp app) async {
    final value = await channel.invokeMapMethod<String, dynamic>(
      'prepare',
      app.package,
    );
    final path = value?['path'];
    if (path is! String || path.isEmpty) {
      throw const FormatException('未取得安装包文件');
    }
    return path;
  }
}

class InstalledAppPicker extends StatefulWidget {
  const InstalledAppPicker({super.key, required this.limit});
  final int limit;
  @override
  State<InstalledAppPicker> createState() => _InstalledAppPickerState();
}

class _InstalledAppPickerState extends State<InstalledAppPicker> {
  late Future<List<InstalledApp>> _apps = InstalledAppSharing.list();
  final Map<String, InstalledApp> _selected = {};
  String query = '';
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      child: SizedBox(
        height:
            (MediaQuery.sizeOf(context).height -
                MediaQuery.viewInsetsOf(context).bottom) *
            0.88,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '选择已安装应用',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                    tooltip: '关闭',
                  ),
                ],
              ),
              const Text(
                '分享的是当前手机的安装包，不保证其他手机能安装。分包 ZIP 需专用安装工具；CPU 架构、安卓版本或应用限制不兼容时，请从接收手机的应用商店安装。不包含账号和应用数据。',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: '搜索应用名称或包名',
                ),
                onChanged: (value) =>
                    setState(() => query = value.trim().toLowerCase()),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: FutureBuilder<List<InstalledApp>>(
                  future: _apps,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '无法读取应用列表：${snapshot.error}',
                              textAlign: TextAlign.center,
                            ),
                            TextButton(
                              onPressed: () => setState(
                                () => _apps = InstalledAppSharing.list(),
                              ),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final apps = snapshot.data!
                        .where(
                          (app) =>
                              app.name.toLowerCase().contains(query) ||
                              app.package.toLowerCase().contains(query),
                        )
                        .toList();
                    if (apps.isEmpty) {
                      return const Center(child: Text('没有匹配的可分享用户应用'));
                    }
                    return ListView.builder(
                      itemCount: apps.length,
                      itemBuilder: (context, index) {
                        final app = apps[index];
                        final chosen = _selected.containsKey(app.package);
                        return CheckboxListTile(
                          value: chosen,
                          onChanged:
                              !app.readable ||
                                  (!chosen && _selected.length >= widget.limit)
                              ? null
                              : (value) => setState(() {
                                  if (value == true) {
                                    _selected[app.package] = app;
                                  } else {
                                    _selected.remove(app.package);
                                  }
                                }),
                          secondary: app.icon == null
                              ? const Icon(Icons.apps)
                              : Image.memory(
                                  app.icon!,
                                  width: 36,
                                  height: 36,
                                  errorBuilder: (_, _, _) =>
                                      const Icon(Icons.apps),
                                ),
                          title: Text(
                            app.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${app.version} · ${formatBytes(app.bytes)}\n${!app.readable
                                ? '系统不允许读取安装包'
                                : app.split
                                ? '完整分包 ZIP，需分包安装工具'
                                : '原始 APK'}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          isThreeLine: true,
                        );
                      },
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FilledButton(
                  onPressed: _selected.isEmpty
                      ? null
                      : () => Navigator.pop(context, _selected.values.toList()),
                  child: Text('添加所选应用（${_selected.length}/${widget.limit}）'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
