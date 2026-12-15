import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
// Keep the standard import for compatibility with Flutter 3.38+ projects.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:open_filex/open_filex.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'core/engine.dart';
import 'core/models.dart';
import 'core/store.dart';
import 'core/security.dart';
import 'platform/installed_apps.dart';
import 'platform/apk_installation.dart';

const navy = Color(0xFF18364A);
const blue = Color(0xFF176BE8);
const canvas = Color(0xFFF3F6FA);
const muted = Color(0xFF647687);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final support = await getApplicationSupportDirectory();
    final documents = await getApplicationDocumentsDirectory();
    final downloads = Platform.isAndroid ? null : await getDownloadsDirectory();
    final store = AppStore(Directory(p.join(support.path, 'neighbor-send')));
    await store.load(p.join((downloads ?? documents).path, '邻传接收'));
    if (Platform.isAndroid && store.settings['autoName'] == true) {
      try {
        final label = await const MethodChannel(
          'neighbor_send/device',
        ).invokeMethod<String>('name');
        if (label != null && label.trim().isNotEmpty) {
          store.settings['name'] =
              '${label.trim()} · ${store.id.substring(store.id.length - 6).toUpperCase()}';
          await store.save();
        }
      } catch (_) {
        /* The stable device code still distinguishes phones. */
      }
    }
    final engine = NeighborEngine(store);
    await engine.start();
    runApp(NeighborApp(engine: engine));
  } catch (e) {
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(child: SelectableText('邻传启动失败\n$e\n请检查应用存储权限后重新启动。')),
        ),
      ),
    );
  }
}

class NeighborApp extends StatelessWidget {
  const NeighborApp({super.key, required this.engine, this.fontFamily});
  final NeighborEngine engine;
  final String? fontFamily;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '邻传',
    debugShowCheckedModeBanner: false,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    // ignore: deprecated_member_use
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: canvas,
      colorScheme: ColorScheme.fromSeed(
        seedColor: blue,
        primary: blue,
        surface: Colors.white,
        onSurface: navy,
      ),
      fontFamily: fontFamily ?? (Platform.isWindows ? 'Microsoft YaHei' : null),
      appBarTheme: const AppBarTheme(
        backgroundColor: canvas,
        foregroundColor: navy,
        scrolledUnderElevation: 0,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: canvas,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    ),
    home: Home(engine: engine),
  );
}

class Home extends StatefulWidget {
  const Home({super.key, required this.engine});
  final NeighborEngine engine;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  NeighborEngine get engine => widget.engine;
  int page = 0;
  bool picking = false;
  bool backgroundPaused = false;
  bool _backgroundActive = false;
  Future<void> _backgroundUpdates = Future.value();
  void syncBackgroundService() {
    if (!Platform.isAndroid) return;
    final active =
        engine.busy || engine.web.enabled || (engine.pairing?.active ?? false);
    if (active == _backgroundActive) return;
    _backgroundActive = active;
    _backgroundUpdates = _backgroundUpdates.then((_) async {
      try {
        await const MethodChannel(
          'neighbor_send/background',
        ).invokeMethod('setActive', active);
      } catch (e) {
        if (active) {
          _backgroundActive = false;
          message('后台服务启动失败，请保持前台传输：$e');
        }
      }
    });
  }

  String? _offeredSession;
  StreamSubscription<void>? _incomingListener;
  List<File> selected = [];
  Timer? _pairPoll;
  bool _pollingPair = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pairPoll = Timer.periodic(const Duration(seconds: 1), (_) async {
      final current = engine.pairing;
      if (_pollingPair ||
          current == null ||
          current.incoming ||
          !current.pending ||
          !current.localConfirmed) {
        return;
      }
      _pollingPair = true;
      try {
        await engine.pollPairing();
      } catch (e) {
        current.status = '连接失败';
        engine.changed();
        message('配对未完成：$e');
      } finally {
        _pollingPair = false;
      }
    });
    _incomingListener = engine.events.stream.listen((_) {
      syncBackgroundService();
      if (engine.pairing?.incoming == true &&
          engine.pairing!.pending &&
          mounted) {
        setState(() => page = 0);
      }
      final transfer = engine.active;
      if (transfer != null &&
          transfer.incoming &&
          transfer.status == '等待确认' &&
          transfer.id != _offeredSession) {
        _offeredSession = transfer.id;
        if (mounted) setState(() => page = 0);
      }
    });
  }

  @override
  void dispose() {
    _pairPoll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_incomingListener?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!Platform.isAndroid || picking) return;
    // The foreground service maintains an active user-started transfer.
    if (state == AppLifecycleState.paused) {
      backgroundPaused = true;
      syncBackgroundService();
    } else if (state == AppLifecycleState.resumed && backgroundPaused) {
      backgroundPaused = false;
      engine.refresh();
    }
  }

  void message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      message(
        e
            .toString()
            .replaceFirst('HttpException: ', '')
            .replaceFirst('FormatException: ', ''),
      );
    }
  }

  Future<void> pickFiles() async {
    if (picking) return;
    setState(() => picking = true);
    try {
      await guard(() async {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.any,
          allowMultiple: true,
          compressionQuality: 0,
        );
        if (!mounted || result == null) return;
        final files = result.files
            .where((f) => f.path != null && f.path!.isNotEmpty)
            .map((f) => File(f.path!))
            .toList();
        if (files.isEmpty) {
          message('未取得可读取的文件路径，请重新选择本机文件');
          return;
        }
        if (files.length > 200) {
          message('每批最多发送 200 个文件');
          return;
        }
        setState(() => selected = files);
      });
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> pickApplications() async {
    if (picking || engine.busy) return;
    final limit = 200 - selected.length;
    if (limit <= 0) {
      message('本批已满 200 个文件，请清空或先发送');
      return;
    }
    setState(() => picking = true);
    try {
      await guard(() async {
        final apps = await showModalBottomSheet<List<InstalledApp>>(
          context: context,
          isScrollControlled: true,
          builder: (_) => InstalledAppPicker(limit: limit),
        );
        if (!mounted || apps == null || apps.isEmpty) return;
        if (engine.busy) {
          message('请先完成当前传输，再添加应用');
          return;
        }
        var added = 0;
        var failures = 0;
        String? firstFailure;
        message('正在准备 ${apps.length} 个应用安装包…');
        for (final app in apps) {
          try {
            final path = await InstalledAppSharing.prepare(app);
            if (!mounted) return;
            final file = File(path);
            if (!await file.exists()) throw const FormatException('安装包文件不存在');
            if (!mounted) return;
            setState(() => selected.add(file));
            added++;
          } catch (e) {
            failures++;
            firstFailure ??=
                '${app.name}：${e is PlatformException ? e.message : e}';
          }
        }
        if (mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          message(
            '已添加 $added 个应用安装包${failures > 0 ? '，$failures 个失败：$firstFailure' : '，请选择目标设备发送'}',
          );
        }
      });
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> manualConnect() async {
    final host = TextEditingController();
    final port = TextEditingController(text: '53318');
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('手动连接'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('在另一台设备的设置中找到 IPv4 地址。'),
              const SizedBox(height: 16),
              TextField(
                controller: host,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '对方 IPv4 地址',
                  hintText: '192.168.1.8',
                ),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: port,
                decoration: const InputDecoration(labelText: '端口'),
                keyboardType: TextInputType.number,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('连接'),
          ),
        ],
      ),
    );
    if (result == true) {
      await guard(() async {
        await engine.connect(host.text, port: int.tryParse(port.text) ?? 0);
        message('已连接设备');
      });
    }
    // Controllers are disposed after the dialog route finishes its exit animation.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    host.dispose();
    port.dispose();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: engine.events.stream,
    builder: (context, _) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 760;
          return PopScope(
            canPop: !engine.busy,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop) message('请先完成或取消当前传输');
            },
            child: Scaffold(
              body: SafeArea(
                child: Row(
                  children: [
                    if (wide) SizedBox(width: 216, child: _sidebar()),
                    Expanded(
                      child: Column(
                        children: [
                          _header(wide),
                          if (engine.error != null)
                            _notice(
                              engine.error!,
                              error: true,
                              action: () => guard(engine.start),
                            ),
                          if (!engine.running && engine.error == null)
                            _notice(
                              '接收服务未启动',
                              action: () => guard(engine.start),
                            ),
                          Expanded(
                            child: SingleChildScrollView(
                              padding: EdgeInsets.fromLTRB(
                                wide ? 32 : 20,
                                8,
                                wide ? 32 : 20,
                                28,
                              ),
                              child: Align(
                                alignment: Alignment.topCenter,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 1050,
                                  ),
                                  child: switch (page) {
                                    0 => _nearby(wide),
                                    1 => _history(),
                                    _ => _settings(),
                                  },
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              bottomNavigationBar: wide
                  ? null
                  : NavigationBar(
                      selectedIndex: page,
                      onDestinationSelected: (i) => setState(() => page = i),
                      destinations: const [
                        NavigationDestination(
                          icon: Icon(Icons.devices_rounded),
                          label: '附近设备',
                        ),
                        NavigationDestination(
                          icon: Icon(Icons.history_rounded),
                          label: '传输记录',
                        ),
                        NavigationDestination(
                          icon: Icon(Icons.tune_rounded),
                          label: '设置',
                        ),
                      ],
                    ),
            ),
          );
        },
      );
    },
  );

  Widget _sidebar() => ColoredBox(
    color: Colors.white,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 28, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: blue,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.swap_horiz_rounded,
                  color: Colors.white,
                  size: 27,
                ),
              ),
              const SizedBox(width: 12),
              const Text(
                '邻传',
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: navy,
                ),
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.only(top: 10, bottom: 42),
            child: Text(
              '让文件，走近一点。',
              style: TextStyle(color: muted, fontSize: 13),
            ),
          ),
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: page == i ? const Color(0xFFEAF1FF) : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: Icon(
                    [
                      Icons.devices_rounded,
                      Icons.history_rounded,
                      Icons.tune_rounded,
                    ][i],
                    color: page == i ? blue : muted,
                  ),
                  title: Text(
                    ['附近设备', '传输记录', '设置'][i],
                    style: TextStyle(
                      fontWeight: page == i ? FontWeight.w700 : FontWeight.w400,
                      color: page == i ? blue : navy,
                    ),
                  ),
                  onTap: () => setState(() => page = i),
                ),
              ),
            ),
          const Spacer(),
          const Divider(),
          const SizedBox(height: 12),
          const Row(
            children: [
              Icon(Icons.lan_outlined, size: 17, color: muted),
              SizedBox(width: 8),
              Text('文件留在局域网', style: TextStyle(color: muted, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 8),
          const Text('邻传 1.4.1', style: TextStyle(color: muted, fontSize: 12)),
        ],
      ),
    ),
  );

  Widget _header(bool wide) => Padding(
    padding: EdgeInsets.fromLTRB(wide ? 32 : 20, 22, wide ? 32 : 20, 20),
    child: Row(
      children: [
        if (!wide) ...[
          const Icon(Icons.swap_horiz_rounded, color: blue, size: 30),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Text(
            wide ? ['附近设备', '传输记录', '设置'][page] : '邻传',
            style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w700),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: engine.running
                ? const Color(0xFFE4F3ED)
                : const Color(0xFFFBE8E6),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.circle,
                size: 7,
                color: engine.running ? const Color(0xFF238362) : Colors.red,
              ),
              const SizedBox(width: 6),
              Text(
                engine.running ? '可接收' : '未启动',
                style: TextStyle(
                  fontSize: 12,
                  color: engine.running ? const Color(0xFF238362) : Colors.red,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _surface(Widget child) => Material(
    color: Colors.white,
    borderRadius: BorderRadius.circular(18),
    child: SizedBox(
      width: double.infinity,
      child: Padding(padding: const EdgeInsets.all(22), child: child),
    ),
  );
  Widget _notice(String text, {bool error = false, VoidCallback? action}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Row(
          children: [
            Icon(
              error ? Icons.error_outline : Icons.info_outline,
              color: error ? Colors.red : blue,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
            if (action != null)
              TextButton(onPressed: action, child: const Text('重试')),
          ],
        ),
      );

  Future<void> webSharing() async {
    await guard(() async {
      if (!engine.web.enabled) engine.startWebShare(List.of(selected));
      var host = engine.addresses.isEmpty
          ? '127.0.0.1'
          : engine.addresses.first;
      await showDialog<void>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => StreamBuilder<void>(
            stream: engine.events.stream,
            builder: (context, _) {
              final enabled = engine.web.enabled;
              final link = enabled
                  ? engine.web.link(host, engine.actualPort)
                  : '';
              return AlertDialog(
                title: const Text('网页传输'),
                content: SizedBox(
                  width: 400,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '另一台设备连接同一个局域网，用浏览器扫码或输入完整链接。无需安装邻传，也不需要电脑。',
                        ),
                        const SizedBox(height: 12),
                        if (enabled) ...[
                          if (engine.addresses.length > 1)
                            DropdownButton<String>(
                              isExpanded: true,
                              value: host,
                              items: engine.addresses
                                  .map(
                                    (ip) => DropdownMenuItem(
                                      value: ip,
                                      child: Text(ip),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (value) {
                                if (value != null) update(() => host = value);
                              },
                            ),
                          Center(
                            child: Container(
                              color: Colors.white,
                              padding: const EdgeInsets.all(8),
                              child: QrImageView(data: link, size: 220),
                            ),
                          ),
                          SelectableText(link),
                          TextButton.icon(
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: link),
                              );
                              message('完整链接已复制');
                            },
                            icon: const Icon(Icons.copy),
                            label: const Text('复制链接'),
                          ),
                          Text(
                            '已分享 ${engine.web.files.length} 个文件；浏览器上传仍需你确认。',
                          ),
                          const Text(
                            '链接有效期 1 小时；保持邻传运行。关闭此窗口仍继续分享。HTTP 未加密，请仅在可信局域网使用；网页端暂不支持后台和断点续传。',
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                        ] else
                          const Text('分享已关闭或过期，旧链接无法继续访问。'),
                      ],
                    ),
                  ),
                ),
                actions: [
                  if (enabled)
                    TextButton(
                      onPressed: engine.stopWebShare,
                      child: const Text('结束分享'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭窗口'),
                  ),
                ],
              );
            },
          ),
        ),
      );
    });
  }

  String deviceCode(String id) =>
      id.substring(id.length > 6 ? id.length - 6 : 0).toUpperCase();
  Widget _pairCard(Pairing current) => _surface(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${current.incoming ? '配对请求：' : '正在配对：'}${current.peer.name}',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        Text('设备码 ${deviceCode(current.peer.id)} · ${current.peer.host}'),
        const SizedBox(height: 12),
        const Text('请当面或通过可信方式核对两台设备的配对码，相同才确认。设备名称不能证明身份。'),
        Center(
          child: Text(
            current.code,
            style: const TextStyle(
              fontSize: 38,
              fontWeight: FontWeight.bold,
              letterSpacing: 5,
            ),
          ),
        ),
        Text(
          current.pending
              ? (current.localConfirmed ? '本机已确认，等待对方确认…' : '等待双方确认，有效期 2 分钟')
              : (current.status == '等待核对' ? '配对已过期，请重新发起' : current.status),
        ),
        Wrap(
          spacing: 8,
          children: [
            if (current.pending &&
                current.code.length == 6 &&
                !current.localConfirmed)
              FilledButton(
                onPressed: () => guard(engine.confirmPairing),
                child: const Text('配对码相同，确认'),
              ),
            if (current.pending)
              TextButton(
                onPressed: engine.cancelPairing,
                child: const Text('拒绝／取消配对'),
              ),
          ],
        ),
      ],
    ),
  );
  Future<void> pairDevice(Peer peer) async {
    await guard(() async {
      await engine.requestPair(peer);
      if (mounted) setState(() => page = 0);
    });
  }

  Widget _nearby(bool wide) {
    final peers = engine.peers.values.toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final transfer = engine.active;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (engine.pairing != null) ...[
          _pairCard(engine.pairing!),
          const SizedBox(height: 16),
        ],
        _surface(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '文件选好，发给身边的设备。',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '电脑与手机连接同一个 Wi-Fi，打开邻传即可互传。',
                style: TextStyle(color: muted, height: 1.6),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: engine.busy || picking ? null : pickFiles,
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('选择文件'),
                  ),
                  OutlinedButton.icon(
                    onPressed:
                        !engine.running ||
                            picking ||
                            (engine.busy && !engine.web.enabled)
                        ? null
                        : webSharing,
                    icon: const Icon(Icons.qr_code_2),
                    label: Text(engine.web.enabled ? '网页分享中' : '网页传输'),
                  ),
                  if (Platform.isAndroid)
                    OutlinedButton.icon(
                      onPressed: engine.busy || picking
                          ? null
                          : pickApplications,
                      icon: const Icon(Icons.apps_rounded),
                      label: Text(picking ? '正在准备…' : '传应用'),
                    ),
                  if (engine.pendingSend != null && !engine.busy)
                    TextButton.icon(
                      onPressed: picking
                          ? null
                          : () => guard(engine.retryPending),
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('继续上次传输'),
                    ),
                  if (selected.isNotEmpty)
                    TextButton(
                      onPressed: engine.busy || picking
                          ? null
                          : () => setState(() => selected = []),
                      child: const Text('清空选择'),
                    ),
                  Text(
                    selected.isEmpty
                        ? '每批最多 200 个文件，依次传输，保留原文件'
                        : '已选择 ${selected.length} 个文件',
                    style: const TextStyle(color: muted, fontSize: 13),
                  ),
                ],
              ),
              if (selected.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Divider(),
                ...selected
                    .take(5)
                    .map(
                      (f) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.insert_drive_file_outlined,
                              color: blue,
                              size: 19,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                p.basename(f.path),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                if (selected.length > 5)
                  Text(
                    '还有 ${selected.length - 5} 个文件',
                    style: const TextStyle(color: muted),
                  ),
              ],
            ],
          ),
        ),
        if (engine.preparing)
          const Padding(
            padding: EdgeInsets.only(top: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(),
                SizedBox(height: 8),
                Text('正在读取文件并计算校验值，请稍候…'),
              ],
            ),
          ),
        if (transfer != null) ...[
          const SizedBox(height: 18),
          _transfer(transfer),
        ],
        const SizedBox(height: 28),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 16,
          children: [
            Text(
              '可用设备  ${peers.length}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: engine.running ? engine.refresh : null,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('刷新'),
                ),
                TextButton.icon(
                  onPressed: engine.running ? manualConnect : null,
                  icon: const Icon(Icons.add_link_rounded, size: 18),
                  label: const Text('手动连接'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (peers.isEmpty)
          _surface(
            Column(
              children: [
                const SizedBox(height: 12),
                const Icon(
                  Icons.wifi_find_rounded,
                  size: 56,
                  color: Color(0xFF9CB2CB),
                ),
                const SizedBox(height: 16),
                const Text(
                  '等待另一台设备加入',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                const Text(
                  '在电脑或安卓手机上打开邻传。\n没有找到？试试手动输入对方的 IP 地址。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: muted, height: 1.7),
                ),
                const SizedBox(height: 12),
              ],
            ),
          )
        else
          LayoutBuilder(
            builder: (context, box) {
              final columns = box.maxWidth >= 700 ? 2 : 1;
              return Wrap(
                spacing: 14,
                runSpacing: 14,
                children: peers
                    .map(
                      (peer) => SizedBox(
                        width: (box.maxWidth - (columns - 1) * 14) / columns,
                        child: _peer(peer),
                      ),
                    )
                    .toList(),
              );
            },
          ),
        if (engine.discoveryError != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              engine.discoveryError!,
              style: const TextStyle(color: muted, fontSize: 13),
            ),
          ),
        const SizedBox(height: 22),
        const Text(
          '原生加密互传 · 网页分享为 HTTP · 无需账号 · 传输中可切换应用，断开后可继续上次传输',
          style: TextStyle(fontSize: 12, color: muted, height: 1.7),
        ),
      ],
    );
  }

  Widget _peer(Peer peer) => _surface(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFEDF3FD),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                peer.kind == 'mobile'
                    ? Icons.smartphone_rounded
                    : Icons.computer_rounded,
                color: blue,
                size: 30,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    peer.name,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '设备码 ${deviceCode(peer.id)} · ${peer.host}',
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          engine.isPaired(peer)
              ? '已配对 · 加密连接'
              : (engine.identityChanged(peer)
                    ? '设备身份已变化，请重新核对配对'
                    : (peer.securePort == null
                          ? '旧版本设备，请先升级'
                          : '未配对 · 请先核对设备码')),
          style: const TextStyle(color: muted, fontSize: 12),
        ),
        if (!engine.isPaired(peer))
          OutlinedButton.icon(
            onPressed:
                engine.busy ||
                    picking ||
                    peer.securePort == null ||
                    (engine.pairing?.active ?? false)
                ? null
                : () => pairDevice(peer),
            icon: const Icon(Icons.phonelink_lock),
            label: const Text('配对设备'),
          ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed:
                engine.busy ||
                    picking ||
                    selected.isEmpty ||
                    !engine.running ||
                    !engine.isPaired(peer)
                ? null
                : () => guard(() async {
                    await engine.send(peer, List.of(selected));
                  }),
            icon: const Icon(Icons.north_east_rounded, size: 18),
            label: const Text('发送到此设备'),
          ),
        ),
      ],
    ),
  );

  Widget _transfer(Transfer transfer) => _surface(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              transfer.incoming
                  ? Icons.south_west_rounded
                  : Icons.north_east_rounded,
              color: blue,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '${transfer.incoming ? '来自' : '发送给'} ${transfer.peerName}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 17,
                ),
              ),
            ),
            Text(
              transfer.status,
              style: TextStyle(
                color: transfer.status == '失败' ? Colors.red : blue,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          '${transfer.files.length} 个文件 · ${formatBytes(transfer.total)}',
          style: const TextStyle(color: muted),
        ),
        if (transfer.status == '等待确认' && transfer.incoming) ...[
          const SizedBox(height: 12),
          ...transfer.files
              .take(5)
              .map(
                (f) =>
                    Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
          if (transfer.files.length > 5)
            Text('还有 ${transfer.files.length - 5} 个文件'),
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            children: [
              FilledButton(
                onPressed: () => guard(engine.accept),
                child: const Text('接受文件'),
              ),
              TextButton(onPressed: engine.reject, child: const Text('拒绝')),
            ],
          ),
        ] else ...[
          const SizedBox(height: 16),
          LinearProgressIndicator(
            value: transfer.status == '等待确认' ? null : transfer.progress,
            minHeight: 7,
            borderRadius: BorderRadius.circular(5),
          ),
          const SizedBox(height: 10),
          Text(
            transfer.current.isEmpty
                ? (transfer.status == '等待确认'
                      ? '等待对方确认，60 秒后自动结束'
                      : transfer.status)
                : transfer.current,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          Text(
            '${transfer.completed}/${transfer.files.length} 个已完成 · ${formatBytes(transfer.bytes)} / ${formatBytes(transfer.total)}${transfer.status == '传输中' ? ' · ${formatBytes(transfer.speed)}/s' : ''}',
            style: const TextStyle(color: muted, fontSize: 12),
          ),
          if (transfer.timeEstimateLabel().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                transfer.timeEstimateLabel(),
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            ),
          if (!transfer.terminal)
            TextButton(onPressed: engine.cancel, child: const Text('停止并保留断点')),
        ],
        if (transfer.resumedBytes > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '已从断点恢复 ${formatBytes(transfer.resumedBytes)}，速度仅统计本次传输',
              style: const TextStyle(color: blue, fontSize: 12),
            ),
          ),
        if (transfer.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              transfer.error!,
              style: const TextStyle(color: Colors.red, fontSize: 13),
            ),
          ),
        if (transfer.status == '已完成')
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              transfer.sourceHashVerified
                  ? '所有文件已通过 SHA-256 完整性校验'
                  : '网页上传已保存；未进行发送端原文件哈希比对',
              style: TextStyle(color: Color(0xFF238362), fontSize: 13),
            ),
          ),
        if (transfer.paths.isNotEmpty) ...[
          const SizedBox(height: 10),
          ...transfer.paths.map(_fileActions),
        ],
      ],
    ),
  );

  Widget _fileActions(String path) => Row(
    children: [
      Expanded(
        child: Text(
          p.basename(path),
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13),
        ),
      ),
      TextButton(
        onPressed: () => guard(() async {
          if (Platform.isAndroid && p.extension(path).toLowerCase() == '.apk') {
            final allowed = await ApkInstallation.ensureAllowed(() async {
              if (!mounted) return false;
              return await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('允许邻传请求安装应用'),
                      content: const Text(
                        '要安装收到的 APK，需要在系统设置中开启邻传的“允许来自此来源的应用”。只安装你信任的安装包。开启后返回邻传，再次点击“安装”，由系统安装器确认。',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('暂不'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const Text('去设置'),
                        ),
                      ],
                    ),
                  ) ??
                  false;
            });
            if (!allowed) return;
          }
          final result = await OpenFilex.open(path);
          if (result.type != ResultType.done) message(result.message);
        }),
        child: Text(
          Platform.isAndroid && p.extension(path).toLowerCase() == '.apk'
              ? '安装'
              : '打开',
        ),
      ),
      if (Platform.isAndroid)
        TextButton(
          onPressed: () async {
            picking = true;
            await guard(() async {
              final result = await const MethodChannel('neighbor_send/files')
                  .invokeMethod<bool>('export', {
                    'path': path,
                    'name': p.basename(path),
                  });
              if (result == true) message('文件已导出');
            });
            picking = false;
          },
          child: const Text('导出'),
        ),
    ],
  );

  Widget _history() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          const Expanded(
            child: Text(
              '每一次传递，都有记录。',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            tooltip: '清空记录',
            onPressed: engine.store.history.isEmpty
                ? null
                : () async {
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('清空传输记录？'),
                        content: const Text('只清除记录，已接收的文件会保留。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('清空'),
                          ),
                        ],
                      ),
                    );
                    if (yes == true) {
                      engine.store.history.clear();
                      await engine.store.save();
                      engine.changed();
                    }
                  },
            icon: const Icon(Icons.delete_outline_rounded),
          ),
        ],
      ),
      const SizedBox(height: 18),
      if (engine.store.history.isEmpty)
        _surface(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 36),
            child: Column(
              children: [
                Icon(Icons.history_rounded, size: 48, color: muted),
                SizedBox(height: 16),
                Text('还没有传输记录', style: TextStyle(fontSize: 17)),
                SizedBox(height: 8),
                Text('完成一次发送或接收后，就会显示在这里。', style: TextStyle(color: muted)),
              ],
            ),
          ),
        )
      else
        ...engine.store.history.map(
          (item) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _surface(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        item['incoming'] == true
                            ? Icons.south_west_rounded
                            : Icons.north_east_rounded,
                        color: blue,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '${item['incoming'] == true ? '来自' : '发送给'} ${item['peer']}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        '${item['status']}',
                        style: TextStyle(
                          color: item['status'] == '失败' ? Colors.red : muted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '${item['count']} 个文件 · ${formatBytes((item['bytes'] as num?) ?? 0)}',
                    style: const TextStyle(color: muted),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    (item['time'] as String)
                        .replaceFirst('T', ' ')
                        .split('.')
                        .first,
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
                  if (item['error'] != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '${item['error']}',
                        style: const TextStyle(color: Colors.red, fontSize: 12),
                      ),
                    ),
                  ...(item['paths'] as List? ?? []).whereType<String>().map(
                    _fileActions,
                  ),
                ],
              ),
            ),
          ),
        ),
    ],
  );

  Widget _settings() => _surface(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '本机设备',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 14),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('设备名称'),
          subtitle: Text(
            '${engine.store.name}\n本机设备码 ${deviceCode(engine.store.id)}',
          ),
          trailing: const Icon(Icons.edit_outlined),
          onTap: engine.busy ? null : _rename,
        ),
        const SizedBox(height: 12),
        const Text('已配对设备', style: TextStyle(fontWeight: FontWeight.w600)),
        if (engine.security.trusted.isEmpty)
          const Text('暂无已配对设备', style: TextStyle(color: muted)),
        ...engine.security.trusted.entries.map(
          (entry) => ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(entry.value['name'] as String),
            subtitle: Text('设备码 ${deviceCode(entry.key)}'),
            trailing: TextButton(
              onPressed: engine.busy
                  ? null
                  : () => guard(() => engine.unpair(entry.key)),
              child: const Text('取消配对'),
            ),
          ),
        ),
        const Divider(),
        const SizedBox(height: 12),
        const Text('连接地址', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        if (engine.addresses.isEmpty)
          const Text(
            '没有找到局域网 IPv4 地址，请连接 Wi-Fi 后重启软件。',
            style: TextStyle(color: muted),
          ),
        ...engine.addresses.map(
          (address) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText('$address:${engine.actualPort}'),
                ),
                IconButton(
                  tooltip: '复制地址',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: address));
                    message('IPv4 地址已复制');
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                ),
              ],
            ),
          ),
        ),
        const Divider(),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('接收位置'),
          subtitle: SelectableText(engine.store.receivePath),
          trailing: Platform.isAndroid
              ? null
              : const Icon(Icons.folder_open_outlined),
          onTap: Platform.isAndroid || engine.busy
              ? null
              : () => guard(() async {
                  final directory = await FilePicker.platform
                      .getDirectoryPath();
                  if (directory != null) {
                    engine.store.settings['receivePath'] = directory;
                    await engine.store.save();
                    engine.changed();
                  }
                }),
        ),
        if (Platform.isAndroid)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              '文件保存在应用目录，可在传输记录中打开或导出。卸载应用会删除应用目录中的文件。',
              style: TextStyle(color: muted, fontSize: 12, height: 1.7),
            ),
          ),
        const Divider(),
        const SizedBox(height: 14),
        const Text('连接遇到问题？', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        const Text(
          '• 两台设备连接同一个允许互访的 Wi-Fi。\n• 在 Windows 防火墙中允许邻传访问专用网络。\n• Mac 请在系统设置中允许邻传访问本地网络。\n• 校园网或访客网络可能隔离设备，可换用路由器或热点。\n• 自动发现失败时，手动输入另一台设备的 IPv4 地址。\n• 传输时允许后台服务通知；断开后点击“继续上次传输”，对方确认后续传。',
          style: TextStyle(color: muted, height: 1.9),
        ),
        const SizedBox(height: 18),
        const Text(
          '邻传 1.4.1\n原生客户端使用 TLS 加密及设备配对。网页分享仍为 HTTP，仅在可信网络使用。\n无需注册，文件不经过云端。',
          style: TextStyle(color: muted, fontSize: 12, height: 1.8),
        ),
        TextButton(
          onPressed: () => showLicensePage(
            context: context,
            applicationName: '邻传',
            applicationVersion: '1.2.0',
          ),
          child: const Text('开源组件许可'),
        ),
        if (engine.store.lastError != null)
          Text(
            engine.store.lastError!,
            style: const TextStyle(color: Colors.red),
          ),
      ],
    ),
  );

  Future<void> _rename() async {
    final controller = TextEditingController(text: engine.store.name);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('修改设备名称'),
        content: TextField(
          controller: controller,
          maxLength: 40,
          autofocus: true,
          decoration: const InputDecoration(labelText: '设备名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final name = controller.text.trim();
              if (name.isNotEmpty) Navigator.pop(context, name);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != null) {
      engine.store.settings['name'] = result;
      engine.store.settings['autoName'] = false;
      await engine.store.save();
      engine.refresh();
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
    controller.dispose();
  }
}
