import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'discovery.dart';
import 'resume.dart';
import 'web_share.dart';
import 'security.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'models.dart';
import 'store.dart';

class NeighborEngine {
  NeighborEngine(
    this.store, {
    this.port = 53318,
    this.discoveryEnabled = true,
    this.discoveryPort = 53318,
    this.subnetDiscoveryEnabled = true,
    this.confirmationTimeout = const Duration(seconds: 60),
    this.idleTimeout = const Duration(seconds: 30),
  });
  final AppStore store;
  late final security = SecurityIdentity(
    Directory(p.join(store.root.path, 'security')),
  );
  Pairing? pairing;
  bool _pairingBusy = false;
  final Map<String, Pairing> _pairRequests = {};
  final Map<String, DateTime> _pairAttempts = {};
  bool isPaired(Peer peer) => security.matches(peer);
  bool identityChanged(Peer peer) =>
      security.trusted.containsKey(peer.id) && !isPaired(peer);
  HttpClient secureClient(Peer peer) => security.client(peer);
  void authorizeRequest(HttpClientRequest request, Peer peer) =>
      security.attach(request, peer, store.id);

  late final ResumeCache resumeCache = ResumeCache(
    Directory(p.join(store.root.path, 'resume')),
  );
  final web = WebShare();
  void startWebShare(List<File> files) {
    if (!running || busy) throw const HttpException('请先启动服务并结束当前传输');
    stopWebShare();
    web.start(files);
    changed();
  }

  void stopWebShare() {
    if (active != null &&
        web.sessions.contains(active!.id) &&
        !active!.terminal) {
      _finish(active!, '已取消', '网页分享已结束');
    }
    web.stop();
    changed();
  }

  Map<String, dynamic>? pendingSend;
  File get _pendingFile => File(p.join(store.root.path, 'pending-send.json'));
  Future<void> retryPending() async {
    final pending = pendingSend;
    if (pending == null) return;
    final peer =
        peers[pending['peerId']] ??
        await connect(pending['host'] as String, port: pending['port'] as int);
    if (peer.id != pending['peerId']) {
      throw const FormatException('目标设备身份改变，请重新选择设备');
    }
    await send(
      peer,
      (pending['paths'] as List).cast<String>().map(File.new).toList(),
    );
  }

  Future<void> _savePending(Map<String, dynamic>? value) async {
    pendingSend = value;
    if (value == null) {
      if (await _pendingFile.exists()) await _pendingFile.delete();
    } else {
      await store.root.create(recursive: true);
      final temp = File('${_pendingFile.path}.tmp');
      await temp.writeAsString(jsonEncode(value), flush: true);
      await temp.rename(_pendingFile.path);
    }
    changed();
  }

  final int port;
  final bool discoveryEnabled;
  final int discoveryPort;
  final bool subnetDiscoveryEnabled;
  final Duration confirmationTimeout;
  final Duration idleTimeout;
  final Set<String> _manualPeers = {};
  final Set<String> _probing = {};
  final Map<String, Peer> peers = {};
  final Map<String, Transfer> _sessions = {};
  final events = StreamController<void>.broadcast();
  HttpServer? _server;
  HttpServer? _secureServer;
  int get securePort => _secureServer!.port;
  RawDatagramSocket? _udp;
  Timer? _timer;
  final List<InternetAddress> _discoveryAddresses = [];
  final Set<HttpClient> _discoveryClients = {};
  bool _scanning = false;
  int _generation = 0;
  DateTime _lastScan = DateTime.fromMillisecondsSinceEpoch(0);
  HttpClient? _sendingClient;
  Transfer? active;
  Peer? _sendingPeer;
  String? _remoteSession;
  bool preparing = false;
  bool running = false;
  String? error;
  String? discoveryError;
  List<String> addresses = [];
  int get actualPort => _server?.port ?? port;
  String get kind => Platform.isAndroid ? 'mobile' : 'desktop';
  DateTime _lastEmit = DateTime.fromMillisecondsSinceEpoch(0);

  void changed({bool progress = false}) {
    if (events.isClosed) return;
    if (progress && DateTime.now().difference(_lastEmit).inMilliseconds < 100) {
      return;
    }
    _lastEmit = DateTime.now();
    events.add(null);
  }

  Map<String, dynamic> get info => {
    'app': 'neighbor-send',
    'version': 1,
    'resumeVersion': 1,
    'securePort': _secureServer?.port,
    'fingerprint': _secureServer == null ? null : security.fingerprint,
    'securityVersion': 1,
    'id': store.id,
    'name': store.name,
    'kind': kind,
    'port': actualPort,
  };
  bool get busy =>
      web.downloads > 0 ||
      preparing ||
      _sendingClient != null ||
      (active != null && (!active!.terminal || active!.writing));

  Future<void> start() async {
    if (running) return;
    _generation++;
    try {
      await security.load();
      _secureServer = await HttpServer.bindSecure(
        InternetAddress.anyIPv4,
        port == 0 ? 0 : port + 1,
        security.context,
      );
      _secureServer!.idleTimeout = const Duration(seconds: 35);
      _secureServer!.listen(
        (request) => unawaited(_handle(request, secure: true)),
      );
      _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      _server!.idleTimeout = const Duration(seconds: 35);
      _server!.listen((request) {
        unawaited(_handle(request));
      });
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      addresses = interfaces
          .expand((i) => i.addresses)
          .map((a) => a.address)
          .toList();
      running = true;
      try {
        pendingSend =
            jsonDecode(await _pendingFile.readAsString())
                as Map<String, dynamic>;
      } catch (_) {
        pendingSend = null;
      }
      await resumeCache.expire();
      error = null;
      if (discoveryEnabled) {
        await _startDiscovery(interfaces);
        if (subnetDiscoveryEnabled) unawaited(discoverLocal());
      }
      _timer = Timer.periodic(const Duration(seconds: 2), (_) {
        if (web.token != null && !web.enabled) stopWebShare();
        _tick();
      });
    } catch (e) {
      await _server?.close(force: true);
      await _secureServer?.close(force: true);
      _secureServer = null;
      _server = null;
      running = false;
      error = '无法启动接收服务（端口 $port）：$e';
    }
    changed();
  }

  Future<void> _startDiscovery(List<NetworkInterface> interfaces) async {
    try {
      _udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
        reusePort: !Platform.isWindows,
      );
      _udp!.broadcastEnabled = true;
      _udp!.multicastHops = 1;
      _discoveryAddresses
        ..clear()
        ..addAll(interfaces.expand((i) => i.addresses));
      discoveryError = null;
      var joined = false;
      for (final interface in interfaces) {
        try {
          _udp!.joinMulticast(InternetAddress('224.0.0.168'), interface);
          joined = true;
        } catch (_) {
          /* Try other interfaces. */
        }
      }
      if (!joined) discoveryError = '组播不可用，正在使用广播与局域网探测。';
      _udp!.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          Datagram? datagram;
          while ((datagram = _udp!.receive()) != null) {
            try {
              final data =
                  jsonDecode(utf8.decode(datagram!.data))
                      as Map<String, dynamic>;
              final peer = _parsePeer(data, datagram.address.address);
              if (peer.id != store.id) {
                peers[peer.id] = peer;
                if (data['announce'] == true) {
                  _sendAnnouncement(
                    datagram.address,
                    datagram.port,
                    reply: true,
                  );
                }
                changed();
              }
            } catch (_) {
              /* Ignore unrelated / malformed datagrams. */
            }
          }
        },
        onError: (Object e) {
          discoveryError = '自动发现不可用，请使用手动连接：$e';
          changed();
        },
      );
      _announce();
    } catch (e) {
      discoveryError = '自动发现不可用，请使用手动连接：$e';
    }
  }

  void _sendAnnouncement(InternetAddress host, int port, {bool reply = false}) {
    try {
      _udp?.send(
        utf8.encode(jsonEncode({...info, 'announce': !reply})),
        host,
        port,
      );
    } catch (_) {
      // Other discovery paths remain available on restricted networks.
    }
  }

  void _announce() {
    final socket = _udp;
    if (socket == null) return;
    for (final address in _discoveryAddresses) {
      try {
        // IP_MULTICAST_IF takes a native IPv4 address, not an interface index.
        // Dart's deprecated multicastInterface setter is not implemented.
        socket.setRawOption(
          RawSocketOption(
            RawSocketOption.levelIPv4,
            Platform.isLinux || Platform.isAndroid ? 32 : 9,
            address.rawAddress,
          ),
        );
        _sendAnnouncement(InternetAddress('224.0.0.168'), discoveryPort);
      } catch (_) {}
    }
    _sendAnnouncement(InternetAddress('255.255.255.255'), discoveryPort);
    for (final host in localBroadcasts(addresses)) {
      _sendAnnouncement(InternetAddress(host), discoveryPort);
    }
  }

  /// Bounded unicast fallback for Wi-Fi that filters multicast and broadcast.
  /// Only the local private /24 neighborhoods and this app's port are probed.
  Future<void> discoverLocal({List<String>? hosts, int port = 53318}) async {
    if (!running || _scanning) return;
    _scanning = true;
    _lastScan = DateTime.now();
    final generation = _generation;
    final candidates = (hosts ?? localCandidates(addresses)).iterator;
    Future<void> worker() async {
      while (running && generation == _generation && candidates.moveNext()) {
        final host = candidates.current;
        if (addresses.contains(host)) continue;
        if (peers.values.any(
          (peer) => peer.host == host && peer.port == port,
        )) {
          continue;
        }
        final client = HttpClient()
          ..connectionTimeout = const Duration(milliseconds: 450);
        _discoveryClients.add(client);
        try {
          await connect(
            host,
            port: port,
            client: client,
          ).timeout(const Duration(milliseconds: 1100));
        } catch (_) {
          // Most addresses have no NeighborSend server.
        } finally {
          client.close(force: true);
          _discoveryClients.remove(client);
        }
      }
    }

    try {
      await Future.wait(List.generate(16, (_) => worker()));
    } finally {
      _scanning = false;
    }
  }

  void refresh() {
    unawaited(_refreshInterfaces());
  }

  Future<void> _refreshInterfaces() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      if (!running) return;
      addresses = interfaces
          .expand((i) => i.addresses)
          .map((a) => a.address)
          .toList();
      _discoveryAddresses
        ..clear()
        ..addAll(interfaces.expand((i) => i.addresses));
      final socket = _udp;
      if (socket != null) {
        for (final interface in interfaces) {
          try {
            socket.joinMulticast(InternetAddress('224.0.0.168'), interface);
          } catch (_) {
            /* Existing membership or an unavailable interface. */
          }
        }
      }
      _announce();
      if (discoveryEnabled && subnetDiscoveryEnabled) {
        unawaited(discoverLocal());
      }
    } catch (_) {
      discoveryError = '无法刷新网络地址，请检查 Wi-Fi 后重试。';
    }
    changed();
  }

  void _tick() {
    peers.removeWhere(
      (_, peer) =>
          !_manualPeers.contains(peer.id) &&
          DateTime.now().difference(peer.seen).inSeconds > 16,
    );
    _announce();
    if (discoveryEnabled &&
        subnetDiscoveryEnabled &&
        DateTime.now().difference(_lastScan).inSeconds >= 30) {
      unawaited(discoverLocal());
    }
    _sessions.removeWhere(
      (_, transfer) =>
          transfer.terminal &&
          !transfer.writing &&
          DateTime.now().difference(transfer.activity).inSeconds > 120,
    );
    for (final id in _manualPeers.toList()) {
      final peer = peers[id];
      if (peer != null &&
          !_probing.contains(id) &&
          DateTime.now().difference(peer.seen).inSeconds >= 8) {
        _probing.add(id);
        unawaited(_probeManual(peer));
      }
    }
    final transfer = active;
    if (transfer != null && !transfer.terminal) {
      final seconds = DateTime.now().difference(transfer.activity).inSeconds;
      if ((transfer.status == '等待确认' &&
              seconds >= confirmationTimeout.inSeconds) ||
          (transfer.status == '传输中' && seconds >= idleTimeout.inSeconds)) {
        _finish(transfer, '失败', '等待确认或传输超时，请重新发送');
        if (!transfer.incoming) _sendingClient?.close(force: true);
      }
    }
    changed();
  }

  Peer _parsePeer(Map<String, dynamic> data, String host) {
    if (data['app'] != 'neighbor-send' ||
        data['version'] != 1 ||
        data['id'] is! String ||
        !RegExp(r'^[a-f0-9]{48}$').hasMatch(data['id']) ||
        data['name'] is! String ||
        data['port'] is! int ||
        data['port'] < 1 ||
        data['port'] > 65535) {
      throw const FormatException('目标不是兼容的邻传设备');
    }
    return Peer(
      id: data['id'],
      name: (data['name'] as String).substring(
        0,
        (data['name'] as String).length.clamp(0, 80),
      ),
      host: host,
      port: data['port'],
      securePort:
          data['securePort'] is int &&
              data['securePort'] > 0 &&
              data['securePort'] <= 65535
          ? data['securePort']
          : null,
      fingerprint:
          data['fingerprint'] is String &&
              RegExp(r'^[a-f0-9]{64}$').hasMatch(data['fingerprint'])
          ? data['fingerprint']
          : null,
      kind: data['kind'] == 'mobile' ? 'mobile' : 'desktop',
    );
  }

  Future<Peer> connect(
    String host, {
    int port = 53318,
    HttpClient? client,
  }) async {
    final generation = _generation;
    final address = InternetAddress.tryParse(host.trim());
    if (address == null ||
        address.type != InternetAddressType.IPv4 ||
        port < 1 ||
        port > 65535) {
      throw const FormatException('请输入有效的 IPv4 地址和端口');
    }
    final probe = Peer(
      id: '',
      name: '',
      host: address.address,
      port: port,
      kind: 'desktop',
    );
    Map<String, dynamic> data;
    try {
      data = await _json(probe, 'register', body: info, client: client);
    } on HttpException {
      // An older client still exposes its info endpoint.
      data = await _json(probe, 'info', client: client);
    }
    if (!running || generation != _generation) {
      throw const HttpException('接收服务已停止');
    }
    final peer = _parsePeer(data, address.address);
    if (peer.id == store.id) throw const FormatException('这是本机地址，请填写另一台设备的地址');
    peers[peer.id] = peer;
    _manualPeers.add(peer.id);
    changed();
    return peer;
  }

  Future<void> _probeManual(Peer peer) async {
    final generation = _generation;
    try {
      final data = await _json(peer, 'register', body: info);
      if (!running || generation != _generation) return;
      final fresh = _parsePeer(data, peer.host);
      if (fresh.id != peer.id) throw const FormatException('设备身份改变');
      peers[peer.id] = fresh;
    } catch (_) {
      peers.remove(peer.id);
      _manualPeers.remove(peer.id);
    } finally {
      _probing.remove(peer.id);
      changed();
    }
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    var count = 0;
    final bytes = <int>[];
    await for (final chunk in request.timeout(const Duration(seconds: 30))) {
      count += chunk.length;
      if (count > 1024 * 1024) throw const FormatException('请求信息过大');
      bytes.addAll(chunk);
    }
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  Future<void> _respond(
    HttpResponse response,
    int status,
    Map<String, dynamic> data,
  ) async {
    response.statusCode = status;
    response.headers.set('Cache-Control', 'no-store');
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(data));
    await response.close();
  }

  Transfer _authorized(HttpRequest request) {
    final transfer = _sessions[request.uri.queryParameters['session']];
    if (transfer == null ||
        !transfer.incoming ||
        (transfer.sourceHashVerified &&
            transfer.peerId != request.headers.value('X-Neighbor-Id')) ||
        request.uri.queryParameters['session'] != transfer.id ||
        request.uri.queryParameters['token'] != transfer.token ||
        request.connectionInfo?.remoteAddress.address !=
            transfer.remoteAddress) {
      throw const HttpException('传输会话无效');
    }
    return transfer;
  }

  Future<void> _handle(HttpRequest request, {bool secure = false}) async {
    try {
      final route = request.uri.path;
      if (route == '/web' || route.startsWith('/web/')) {
        await web.handle(
          request,
          store.name,
          (route) => _handleWeb(request, route),
          changed,
        );
        return;
      }
      if (route == '/neighbor/v1/info' && request.method == 'GET') {
        await _respond(request.response, 200, info);
        return;
      }
      if (route == '/neighbor/v1/register' && request.method == 'POST') {
        final data = await _readJson(request);
        final source = _parsePeer(
          data,
          request.connectionInfo!.remoteAddress.address,
        );
        if (source.id != store.id && running) {
          peers[source.id] = source;
          _manualPeers.add(source.id);
          changed();
        }
        await _respond(request.response, 200, info);
        return;
      }
      if (!secure) {
        await _respond(request.response, 426, {
          'error': '请更新双方邻传并配对，原生传输仅使用加密连接',
        });
        return;
      }
      if (route.startsWith('/neighbor/v1/pair/')) {
        await _handlePair(request);
        return;
      }
      security.authorize(request);
      if (route == '/neighbor/v1/unpair' && request.method == 'POST') {
        final senderId = request.headers.value('X-Neighbor-Id');
        security.trusted.remove(senderId);
        if (pairing?.peer.id == senderId) pairing!.status = '已取消配对';
        await security.save();
        changed();
        await _respond(request.response, 200, {'ok': true});
        return;
      }
      if (route == '/neighbor/v1/prepare' && request.method == 'POST') {
        if (busy) {
          await _respond(request.response, 409, {'error': '对方正在处理另一批文件'});
          return;
        }
        final data = await _readJson(request);
        // Recheck after awaiting request body: two prepares may arrive together.
        if (busy) {
          await _respond(request.response, 409, {'error': '对方正在处理另一批文件'});
          return;
        }
        final source = _parsePeer(
          data['sender'] as Map<String, dynamic>,
          request.connectionInfo!.remoteAddress.address,
        );
        if (source.id != request.headers.value('X-Neighbor-Id') ||
            !isPaired(source)) {
          throw const HttpException('发送方身份不一致');
        }
        peers[source.id] = source;
        _manualPeers.add(source.id);
        final rawFiles = data['files'] as List;
        if (rawFiles.isEmpty || rawFiles.length > 200) {
          throw const FormatException('每批支持 1–200 个文件');
        }
        final files = rawFiles
            .map((f) => FileOffer.fromJson(f as Map<String, dynamic>))
            .toList();
        if (files.map((f) => f.id).toSet().length != files.length) {
          throw const FormatException('文件标识重复');
        }
        final transfer = Transfer(
          id: newId(),
          peerName: source.name,
          peerId: source.id,
          incoming: true,
          files: files,
          remoteAddress: source.host,
        );
        final batch = data['resumeBatch'];
        if (batch is String && RegExp(r'^[a-f0-9]{48}$').hasMatch(batch)) {
          transfer.resumeBatch = '${source.id}:$batch';
        }
        active = transfer;
        if (_sessions.length >= 128) _sessions.remove(_sessions.keys.first);
        _sessions[transfer.id] = transfer;
        changed();
        await _respond(request.response, 200, {
          'session': transfer.id,
          'token': transfer.token,
          'resumeVersion': transfer.resumeBatch == null ? 0 : 1,
        });
        return;
      }
      if (route == '/neighbor/v1/decision' && request.method == 'GET') {
        final transfer = _authorized(request);
        await _respond(request.response, 200, {
          'status': transfer.status,
          'error': transfer.error,
        });
        return;
      }
      if (route == '/neighbor/v1/cancel' && request.method == 'POST') {
        final transfer = _authorized(request);
        if (!transfer.terminal) _finish(transfer, '已取消', '发送方取消了传输');
        await _respond(request.response, 200, {'ok': true});
        return;
      }
      if ((route == '/neighbor/v1/offset' || route == '/neighbor/v1/reset') &&
          request.method == 'POST') {
        final transfer = _authorized(request);
        if (transfer.resumeBatch == null ||
            transfer.status != '传输中' ||
            transfer.writing) {
          throw const HttpException('当前不能查询或修改断点');
        }
        final index = transfer.files.indexWhere(
          (f) => f.id == request.uri.queryParameters['file'],
        );
        if (index < 0) throw const FormatException('文件不在会话中');
        final key = resumeCache.key(transfer.resumeBatch!, index);
        transfer.writing = true;
        transfer.status = '校验中';
        changed();
        try {
          if (route.endsWith('/reset')) await resumeCache.reset(key);
          final state = await resumeCache.state(key, transfer.files[index]);
          if (transfer.terminal) throw const HttpException('会话已停止');
          await _respond(request.response, 200, state);
        } finally {
          transfer.writing = false;
          if (!transfer.terminal) transfer.status = '传输中';
          transfer.activity = DateTime.now();
          changed();
        }
        return;
      }
      if (route == '/neighbor/v1/upload' && request.method == 'POST') {
        await _receive(request, _authorized(request));
        return;
      }
      await _respond(request.response, 404, {'error': '接口不存在'});
    } catch (e) {
      try {
        await _respond(request.response, e is HttpException ? 403 : 400, {
          'error': e is FormatException
              ? e.message
              : (e is HttpException ? e.message : '请求无效或连接中断'),
        });
      } catch (_) {
        /* Connection already closed. */
      }
    }
  }

  Future<Map<String, dynamic>> _pairJson(
    Peer peer,
    String route,
    Map<String, dynamic> body,
  ) async {
    final client = security.client(peer, pairing: true);
    try {
      final request = await client
          .postUrl(peer.uri('pair/$route'))
          .timeout(const Duration(seconds: 10));
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        if (bytes.length + chunk.length > 65536) {
          throw const FormatException('配对响应过大');
        }
        bytes.addAll(chunk);
      }
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (response.statusCode != 200) {
        throw HttpException(data['error']?.toString() ?? '配对失败');
      }
      return data;
    } finally {
      client.close(force: true);
    }
  }

  Future<Pairing> requestPair(Peer peer) async {
    if (_pairingBusy || (pairing?.active ?? false)) {
      throw const HttpException('请先结束当前配对');
    }
    if (peer.securePort == null || peer.fingerprint == null) {
      throw const HttpException('对方需要升级后才能加密配对');
    }
    _pairingBusy = true;
    final nonce = newId(), secret = newId();
    try {
      final data = await _pairJson(peer, 'request', {
        'sender': info,
        'commitment': sha256.convert(utf8.encode(nonce)).toString(),
        'secret': secret,
      });
      if (!running) throw const HttpException('服务已停止');
      await _pairJson(peer, 'reveal', {
        'id': data['id'],
        'capability': data['capability'],
        'nonce': nonce,
      });
      final result = Pairing(
        id: data['id'],
        capability: data['capability'],
        peer: peer,
        incoming: false,
        nonceA: nonce,
        nonceB: data['nonce'],
        secret: secret,
        code: pairingCode(
          info,
          {'id': peer.id, 'fingerprint': peer.fingerprint},
          nonce,
          data['nonce'],
        ),
      );
      pairing = result;
      changed();
      return result;
    } finally {
      _pairingBusy = false;
    }
  }

  Future<void> confirmPairing() async {
    final current = pairing;
    if (current == null || !current.pending) {
      throw const HttpException('配对已结束或过期');
    }
    if (current.incoming) {
      current.localConfirmed = true;
      await _completePair(current);
    } else {
      final data = await _pairJson(current.peer, 'confirm', {
        'id': current.id,
        'capability': current.capability,
      });
      current.localConfirmed = true;
      await _applyPairResult(current, data);
    }
    changed();
  }

  Future<void> pollPairing() async {
    final current = pairing;
    if (current == null || current.incoming || !current.pending) return;
    final data = await _pairJson(current.peer, 'status', {
      'id': current.id,
      'capability': current.capability,
    });
    if (pairing != current || !current.pending) return;
    await _applyPairResult(current, data);
    changed();
  }

  Future<void> _applyPairResult(
    Pairing current,
    Map<String, dynamic> data,
  ) async {
    if (data['status'] == '已配对') {
      if (!current.localConfirmed ||
          !current.pending ||
          data['secret'] is! String ||
          !RegExp(r'^[a-f0-9]{48}$').hasMatch(data['secret'])) {
        throw const HttpException('配对状态无效');
      }
      await _persistTrust(current, {
        'name': current.peer.name,
        'fingerprint': current.peer.fingerprint,
        'incoming': current.secret,
        'outgoing': data['secret'],
      });
    } else if (!['等待核对', '正在保存'].contains(data['status'])) {
      current.status = data['status']?.toString() ?? '已拒绝';
    }
  }

  Future<void> _completePair(Pairing current) async {
    if (current.pending && current.localConfirmed && current.remoteConfirmed) {
      await _persistTrust(current, {
        'name': current.peer.name,
        'fingerprint': current.peer.fingerprint,
        'incoming': current.secret,
        'outgoing': current.remoteSecret,
      });
    }
  }

  Future<void> _persistTrust(
    Pairing current,
    Map<String, dynamic> record,
  ) async {
    final previous = security.trusted[current.peer.id];
    current.status = '正在保存';
    security.trusted[current.peer.id] = record;
    try {
      await security.save();
      if (current.status == '正在保存') {
        current.status = '已配对';
      } else {
        if (previous == null) {
          security.trusted.remove(current.peer.id);
        } else {
          security.trusted[current.peer.id] = previous;
        }
        await security.save();
      }
    } catch (_) {
      if (previous == null) {
        security.trusted.remove(current.peer.id);
      } else {
        security.trusted[current.peer.id] = previous;
      }
      current.status = '保存失败';
      rethrow;
    }
  }

  void cancelPairing() {
    final current = pairing;
    if (current != null && current.active) {
      current.status = '已拒绝';
      if (!current.incoming) {
        unawaited(
          _pairJson(current.peer, 'cancel', {
            'id': current.id,
            'capability': current.capability,
          }).catchError((_) => <String, dynamic>{}),
        );
      }
      changed();
    }
  }

  Future<void> unpair(String id) async {
    if (busy || pairing?.status == '正在保存') {
      throw const HttpException('请先结束当前传输或配对');
    }
    final peer = peers[id];
    if (peer != null && isPaired(peer)) {
      try {
        await _json(peer, 'unpair', body: {});
      } catch (_) {
        /* Local revocation always applies. */
      }
    }
    security.trusted.remove(id);
    if (pairing?.peer.id == id) pairing!.status = '已取消配对';
    await security.save();
    changed();
  }

  Future<void> _handlePair(HttpRequest request) async {
    if (request.method != 'POST') throw const HttpException('配对仅支持 POST');
    final data = await _readJson(request);
    final route = request.uri.path.split('/').last;
    if (route == 'request') {
      final source = _parsePeer(
        data['sender'] as Map<String, dynamic>,
        request.connectionInfo!.remoteAddress.address,
      );
      if (source.id == store.id ||
          source.fingerprint == null ||
          source.securePort == null ||
          data['commitment'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(data['commitment']) ||
          data['secret'] is! String ||
          !RegExp(r'^[a-f0-9]{48}$').hasMatch(data['secret'])) {
        throw const FormatException('无效配对请求');
      }
      if (_pairingBusy || (pairing?.active ?? false)) {
        throw const HttpException('对方正在核对其他设备');
      }
      final address = request.connectionInfo!.remoteAddress.address;
      final last = _pairAttempts[address];
      if (last != null && DateTime.now().difference(last).inSeconds < 5) {
        throw const HttpException('配对请求过于频繁');
      }
      if (_pairAttempts.length > 128) _pairAttempts.clear();
      _pairAttempts[address] = DateTime.now();
      final nonce = newId();
      final current = Pairing(
        id: newId(),
        capability: newId(),
        peer: source,
        incoming: true,
        nonceA: '',
        commitment: data['commitment'],
        nonceB: nonce,
        secret: newId(),
        remoteSecret: data['secret'],
        code: '',
      );
      if (_pairRequests.length >= 32) {
        _pairRequests.remove(_pairRequests.keys.first);
      }
      _pairRequests[current.id] = current;
      peers[source.id] = source;
      pairing = current;
      changed();
      await _respond(request.response, 200, {
        'id': current.id,
        'capability': current.capability,
        'nonce': nonce,
      });
      return;
    }
    final current = _pairRequests[data['id']];
    if (current == null ||
        !constantEqual(
          current.capability,
          data['capability']?.toString() ?? '',
        ) ||
        current.peer.host != request.connectionInfo!.remoteAddress.address ||
        DateTime.now().isAfter(current.expires)) {
      throw const HttpException('配对会话无效或已过期');
    }
    if (route == 'reveal') {
      final nonce = data['nonce'];
      if (!current.pending ||
          current.code.isNotEmpty ||
          nonce is! String ||
          !RegExp(r'^[a-f0-9]{48}$').hasMatch(nonce) ||
          sha256.convert(utf8.encode(nonce)).toString() != current.commitment) {
        throw const HttpException('配对承诺校验失败');
      }
      current.nonceA = nonce;
      current.code = pairingCode(
        {'id': current.peer.id, 'fingerprint': current.peer.fingerprint},
        info,
        nonce,
        current.nonceB,
      );
    } else if (route == 'confirm') {
      if (current.code.length != 6) throw const HttpException('请先完成配对承诺校验');
      current.remoteConfirmed = true;
      await _completePair(current);
    } else if (route == 'cancel') {
      if (current.active) current.status = '已拒绝';
    } else if (route != 'status') {
      throw const HttpException('配对接口不存在');
    }
    changed();
    await _respond(request.response, 200, {
      'status': current.status,
      if (current.status == '已配对') 'secret': current.secret,
    });
  }

  Future<void> _handleWeb(HttpRequest request, String route) async {
    if (route == '/web/prepare' && request.method == 'POST') {
      if (busy) throw const HttpException('邻传正在处理另一批文件');
      final accessToken = web.token;
      final data = await _readJson(request);
      if (!web.enabled || accessToken != web.token) {
        throw const HttpException('分享已结束');
      }
      if (busy) throw const HttpException('邻传正在处理另一批文件');
      final raw = data['files'];
      if (raw is! List || raw.isEmpty || raw.length > 200) {
        throw const FormatException('每批支持 1–200 个文件');
      }
      final offers = raw
          .map(
            (item) => FileOffer.fromJson({
              'id': newId(),
              'name': item['name'],
              'size': item['size'],
              'sha256': '0' * 64,
            }),
          )
          .toList();
      final transfer = Transfer(
        id: newId(),
        peerName: '网页浏览器',
        sourceHashVerified: false,
        incoming: true,
        files: offers,
        remoteAddress: request.connectionInfo!.remoteAddress.address,
      );
      active = transfer;
      if (_sessions.length >= 128) _sessions.remove(_sessions.keys.first);
      _sessions[transfer.id] = transfer;
      web.sessions.add(transfer.id);
      changed();
      await _respond(request.response, 200, {
        'session': transfer.id,
        'token': transfer.token,
        'files': offers.map((f) => f.id).toList(),
      });
      return;
    }
    if (['/web/decision', '/web/cancel', '/web/upload'].contains(route)) {
      final transfer = _authorized(request);
      if (!web.sessions.contains(transfer.id)) {
        throw const HttpException('网页会话无效');
      }
      if (route == '/web/decision' && request.method == 'GET') {
        await _respond(request.response, 200, {
          'status': transfer.status,
          'error': transfer.error,
        });
      } else if (route == '/web/cancel' && request.method == 'POST') {
        if (!transfer.terminal) _finish(transfer, '已取消', '浏览器停止了传输');
        await _respond(request.response, 200, {'ok': true});
      } else if (route == '/web/upload' && request.method == 'POST') {
        await _receive(request, transfer, verifySourceHash: false);
      } else {
        await _respond(request.response, 405, {'error': '请求方法不支持'});
      }
      return;
    }
    await _respond(request.response, 404, {'error': '页面不存在'});
  }

  Future<void> accept() async {
    final transfer = active;
    if (transfer == null || !transfer.incoming || transfer.status != '等待确认') {
      return;
    }
    try {
      final directory = Directory(store.receivePath);
      await directory.create(recursive: true);
      // Reject/timeout can happen while the directory is being created.
      if (transfer.terminal) return;
      transfer.directory = directory;
      transfer.status = '传输中';
      transfer.started = DateTime.now();
      transfer.activity = DateTime.now();
      changed();
    } catch (e) {
      _finish(transfer, '失败', '接收目录不可写：$e');
    }
  }

  void reject() {
    final transfer = active;
    if (transfer != null && transfer.incoming && transfer.status == '等待确认') {
      _finish(transfer, '已拒绝');
    }
  }

  Future<void> _receive(
    HttpRequest request,
    Transfer transfer, {
    bool verifySourceHash = true,
  }) async {
    if (transfer.status != '传输中' || transfer.writing) {
      await _respond(request.response, 409, {'error': '当前不能接收文件'});
      return;
    }
    if (transfer.resumeBatch != null) {
      await _receiveResumable(request, transfer);
      return;
    }
    final fileId = request.uri.queryParameters['file'];
    final found = transfer.files.where(
      (f) => f.id == fileId && !transfer.uploaded.contains(f.id),
    );
    if (found.isEmpty) {
      await _respond(request.response, 400, {'error': '文件不在本次传输列表中'});
      return;
    }
    final offer = found.first;
    final temp = File(
      p.join(
        transfer.directory!.path,
        '.neighbor-${transfer.id}-${offer.id}.part',
      ),
    );
    IOSink? sink;
    Map<String, dynamic>? success;
    transfer.writing = true;
    var received = 0;
    try {
      transfer.current = offer.name;
      transfer.activity = DateTime.now();
      changed();
      sink = temp.openWrite();
      await for (final chunk in request.timeout(const Duration(seconds: 30))) {
        if (transfer.terminal || (!verifySourceHash && !web.enabled)) {
          throw const HttpException('传输已结束');
        }
        received += chunk.length;
        if (received > offer.size) throw const FormatException('文件大小超过声明值');
        sink.add(chunk);
        // Bound queued disk writes and surface disk-full errors promptly.
        await sink.flush();
        transfer.recordBytes(chunk.length);
        transfer.activity = DateTime.now();
        changed(progress: true);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (transfer.terminal || (!verifySourceHash && !web.enabled)) {
        throw const HttpException('传输已结束');
      }
      if (received != offer.size) throw const FormatException('文件大小不一致');
      // Keep the sender waiting while computing the streaming checksum.
      final digest = await sha256
          .bind(
            temp.openRead().map((chunk) {
              transfer.activity = DateTime.now();
              return chunk;
            }),
          )
          .first;
      if (verifySourceHash && digest.toString() != offer.hash) {
        throw const FormatException('SHA-256 校验不一致');
      }
      if (transfer.terminal || (!verifySourceHash && !web.enabled)) {
        throw const HttpException('传输已结束');
      }
      final destination = uniquePath(transfer.directory!, offer.name);
      await temp.rename(destination);
      transfer.paths.add(destination);
      transfer.uploaded.add(offer.id);
      transfer.status = '传输中';
      transfer.completed++;
      transfer.activity = DateTime.now();
      if (transfer.completed == transfer.files.length) _finish(transfer, '已完成');
      changed();
      success = {'ok': true, 'sha256': digest.toString()};
    } catch (e) {
      if (!transfer.terminal) {
        _finish(transfer, '失败', e is FormatException ? e.message : '接收失败：$e');
      }
      try {
        await _respond(request.response, 422, {
          'error': transfer.error ?? '传输已取消',
        });
      } catch (_) {}
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      transfer.writing = false;
      changed();
    }
    // Complete disk cleanup before acknowledging: the browser immediately sends
    // the next file after this response (notably observable on Windows).
    if (success != null) await _respond(request.response, 200, success);
  }

  Future<void> _receiveResumable(HttpRequest request, Transfer transfer) async {
    final index = transfer.files.indexWhere(
      (f) => f.id == request.uri.queryParameters['file'],
    );
    if (index < 0 || transfer.uploaded.contains(transfer.files[index].id)) {
      throw const FormatException('文件不在待传列表中');
    }
    final offer = transfer.files[index];
    final key = resumeCache.key(transfer.resumeBatch!, index);
    final offset = int.tryParse(request.uri.queryParameters['offset'] ?? '0');
    transfer.writing = true;
    IOSink? sink;
    var discard = false;
    var success = false;
    try {
      final state = await resumeCache.state(key, offer);
      if (offset != state['offset']) throw const FormatException('断点改变，请重试续传');
      transfer.current = offer.name;
      transfer.activity = DateTime.now();
      var received = offset!;
      transfer.bytes += offset;
      transfer.resumedBytes += offset;
      if (state['done'] != true) {
        final temp = resumeCache.part(key);
        sink = temp.openWrite(mode: FileMode.append);
        await for (final chunk in request.timeout(idleTimeout)) {
          if (transfer.terminal) throw const HttpException('会话已停止');
          received += chunk.length;
          if (received > offer.size) {
            discard = true;
            throw const FormatException('文件大小超过声明值');
          }
          sink.add(chunk);
          await sink.flush();
          transfer.activity = DateTime.now();
          transfer.recordBytes(chunk.length);
          changed(progress: true);
        }
        await sink.close();
        sink = null;
        if (received != offer.size) throw const HttpException('连接中断，断点已保留');
        transfer.status = '校验中';
        final digest = await sha256
            .bind(
              temp.openRead().map((chunk) {
                transfer.activity = DateTime.now();
                return chunk;
              }),
            )
            .first;
        if (digest.toString() != offer.hash) {
          discard = true;
          throw const FormatException('SHA-256 校验不一致');
        }
        if (transfer.terminal) throw const HttpException('会话已停止');
        final destination = uniquePath(transfer.directory!, offer.name);
        // Copy into the destination filesystem before rename (cache may be on another disk).
        final targetTemp = File(
          p.join(
            transfer.directory!.path,
            '.neighbor-${transfer.id}-${offer.id}.part',
          ),
        );
        try {
          await temp.copy(targetTemp.path);
          if (transfer.terminal) throw const HttpException('会话已停止');
          await targetTemp.rename(destination);
        } finally {
          if (await targetTemp.exists()) await targetTemp.delete();
        }
        await resumeCache.completed(key, destination, offer.hash);
        await temp.delete();
        transfer.paths.add(destination);
      } else {
        transfer.paths.add(state['path'] as String);
        await request.drain<void>();
      }
      transfer.status = '传输中';
      transfer.uploaded.add(offer.id);
      transfer.completed++;
      if (transfer.completed == transfer.files.length) _finish(transfer, '已完成');
      success = true;
    } catch (e) {
      if (!transfer.terminal) _finish(transfer, '失败', '$e；已保留断点，可重新继续传输');
      try {
        await _respond(request.response, 422, {
          'error': transfer.error ?? '传输停止',
        });
      } catch (_) {}
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      if (discard) {
        await resumeCache.reset(key);
      }
      transfer.writing = false;
      changed();
    }
    if (success) {
      await _respond(request.response, 200, {'ok': true, 'sha256': offer.hash});
    }
  }

  Future<Map<String, dynamic>> _json(
    Peer peer,
    String route, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
    HttpClient? client,
  }) async {
    final ownClient = client == null;
    final discovery = route == 'info' || route == 'register';
    final http = client ?? (discovery ? HttpClient() : secureClient(peer));
    http.connectionTimeout ??= const Duration(seconds: 8);
    http.findProxy = (_) => 'DIRECT';
    try {
      final request = await http
          .openUrl(
            body == null ? 'GET' : 'POST',
            (discovery
                    ? Uri(
                        scheme: 'http',
                        host: peer.host,
                        port: peer.port,
                        path: '/neighbor/v1/$route',
                      )
                    : peer.uri(route))
                .replace(queryParameters: query),
          )
          .timeout(const Duration(seconds: 10));
      if (!discovery) authorizeRequest(request, peer);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(
        route == 'offset' || route == 'reset'
            ? const Duration(minutes: 10)
            : const Duration(seconds: 30),
      );
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        if (bytes.length + chunk.length > 1024 * 1024) {
          throw const FormatException('响应信息过大');
        }
        bytes.addAll(chunk);
      }
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (response.statusCode != 200) {
        throw HttpException(
          data['error']?.toString() ?? '连接失败：${response.statusCode}',
        );
      }
      return data;
    } finally {
      if (ownClient) http.close(force: true);
    }
  }

  Future<void> send(Peer peer, List<File> files) async {
    if (!running) throw const HttpException('请先启动本机接收服务');
    if (!isPaired(peer)) throw const HttpException('请先核对配对码并配对这台设备');
    if (busy) throw const HttpException('请先结束当前传输');
    if (files.isEmpty || files.length > 200) {
      throw const FormatException('每批支持 1–200 个文件');
    }
    preparing = true;
    changed();
    final offers = <FileOffer>[];
    Transfer? transfer;
    try {
      for (final file in files) {
        final digest = await sha256.bind(file.openRead()).first;
        offers.add(
          FileOffer(
            id: newId(),
            name: safeName(p.basename(file.path)),
            size: await file.length(),
            hash: digest.toString(),
          ),
        );
      }
      final fingerprint = sha256
          .convert(
            utf8.encode(
              jsonEncode({
                'peer': peer.id,
                'files': offers.map((f) => [f.name, f.size, f.hash]).toList(),
              }),
            ),
          )
          .toString();
      final batch = pendingSend?['fingerprint'] == fingerprint
          ? pendingSend!['batch'] as String
          : newId();
      await _savePending({
        'fingerprint': fingerprint,
        'batch': batch,
        'peerId': peer.id,
        'host': peer.host,
        'port': peer.port,
        'paths': files.map((f) => f.absolute.path).toList(),
      });
      transfer = Transfer(
        id: newId(),
        peerName: peer.name,
        incoming: false,
        files: offers,
      );
      transfer.resumeBatch = batch;
      active = transfer;
      preparing = false;
      changed();
      final http = secureClient(peer);
      http.findProxy = (_) => 'DIRECT';
      _sendingClient = http;
      _sendingPeer = peer;
      final prepared = await _json(
        peer,
        'prepare',
        body: {
          'sender': info,
          'files': offers.map((f) => f.toJson()).toList(),
          'resumeBatch': batch,
        },
        client: http,
      );
      _remoteSession = prepared['session'] as String;
      _sendingToken = prepared['token'] as String;
      final query = {
        'session': _remoteSession!,
        'token': prepared['token'] as String,
      };
      final deadline = DateTime.now().add(confirmationTimeout);
      while (true) {
        if (transfer.cancelled) {
          await _notifyCancel(peer, query);
          return;
        }
        final decision = await _json(
          peer,
          'decision',
          query: query,
          client: http,
        );
        if (decision['status'] == '传输中') break;
        if (decision['status'] != '等待确认') {
          _finish(
            transfer,
            decision['status'] == '已拒绝'
                ? '已拒绝'
                : decision['status'] == '已取消'
                ? '已取消'
                : '失败',
            decision['error'] as String?,
          );
          return;
        }
        if (DateTime.now().isAfter(deadline)) {
          throw const HttpException('对方未确认接收，已超时');
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      transfer.status = '传输中';
      transfer.started = DateTime.now();
      transfer.activity = DateTime.now();
      changed();
      for (var i = 0; i < files.length; i++) {
        if (transfer.cancelled) return;
        transfer.current = offers[i].name;
        changed();
        var offset = 0;
        final fileQuery = {...query, 'file': offers[i].id};
        if (prepared['resumeVersion'] == 1) {
          transfer.status = '校验中';
          changed();
          var state = await _json(
            peer,
            'offset',
            body: {},
            query: fileQuery,
            client: http,
          );
          offset = state['offset'] as int;
          if (offset < 0 || offset > offers[i].size) {
            throw const FormatException('远端断点无效');
          }
          final prefix = (await sha256.bind(files[i].openRead(0, offset)).first)
              .toString();
          if (prefix != state['prefix']) {
            state = await _json(
              peer,
              'reset',
              body: {},
              query: fileQuery,
              client: http,
            );
            offset = state['offset'] as int;
            if (offset != 0) throw const FormatException('无法重置损坏的断点');
          }
          transfer.bytes += offset;
          transfer.resumedBytes += offset;
          transfer.activity = DateTime.now();
        }
        transfer.status = '传输中';
        final request = await http
            .postUrl(
              peer
                  .uri('upload')
                  .replace(
                    queryParameters: {...fileQuery, 'offset': '$offset'},
                  ),
            )
            .timeout(const Duration(seconds: 10));
        authorizeRequest(request, peer);
        request.contentLength = offers[i].size - offset;
        request.headers.contentType = ContentType.binary;
        await request.addStream(
          files[i].openRead(offset).map((chunk) {
            if (transfer!.cancelled) throw const HttpException('传输已取消');
            transfer.recordBytes(chunk.length);
            transfer.activity = DateTime.now();
            changed(progress: true);
            return chunk;
          }),
        );
        transfer.status = '校验中';
        changed();
        final response = await request.close().timeout(
          const Duration(minutes: 10),
        );
        final result = await utf8.decoder
            .bind(response)
            .join()
            .timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) {
          final data = jsonDecode(result) as Map<String, dynamic>;
          throw HttpException(data['error']?.toString() ?? '对方接收失败');
        }
        final receipt = jsonDecode(result) as Map<String, dynamic>;
        if (receipt['ok'] != true || receipt['sha256'] != offers[i].hash) {
          throw const FormatException('接收方返回的文件校验结果不一致');
        }
        transfer.status = '传输中';
        transfer.completed++;
        changed();
      }
      _finish(transfer, '已完成');
      await _savePending(null);
    } catch (e) {
      if (transfer == null) {
        rethrow;
      }
      if (!transfer.terminal) _finish(transfer, '失败', '发送失败：$e');
      if (transfer.cancelled &&
          transfer.status == '已取消' &&
          _remoteSession != null &&
          _sendingToken != null) {
        await _notifyCancel(peer, {
          'session': _remoteSession!,
          'token': _sendingToken!,
        });
      }
    } finally {
      preparing = false;
      _sendingClient?.close(force: true);
      _sendingClient = null;
      _sendingPeer = null;
      _remoteSession = null;
      _sendingToken = null;
      changed();
    }
  }

  Future<void> _notifyCancel(Peer peer, Map<String, String> query) async {
    try {
      await _json(peer, 'cancel', query: query, body: {});
    } catch (_) {}
  }

  void cancel() {
    final transfer = active;
    if (transfer == null || transfer.terminal) return;
    transfer.cancelled = true;
    final peer = _sendingPeer;
    if (peer != null && _remoteSession != null) {
      // The token lives in the sending session query; closing the connection also
      // interrupts the upload; resumable receivers keep their partial file.
      unawaited(_cancelRemote(peer, transfer));
    }
    // If prepare has not answered, keep its connection long enough to obtain
    // the receiver-issued token, then cancel that exact session in send().
    if (_remoteSession != null) _sendingClient?.close(force: true);
    _finish(transfer, '已取消');
  }

  String? _sendingToken;
  Future<void> _cancelRemote(Peer peer, Transfer transfer) async {
    if (_sendingToken != null) {
      await _notifyCancel(peer, {
        'session': _remoteSession!,
        'token': _sendingToken!,
      });
    }
  }

  void _finish(Transfer transfer, String status, [String? error]) {
    if (transfer.recorded) return;
    transfer.status = status;
    transfer.activity = DateTime.now();
    transfer.error = error;
    if (status != '已完成') transfer.cancelled = true;
    transfer.recorded = true;
    store.history.insert(0, transfer.record());
    if (store.history.length > 200) {
      store.history.removeRange(200, store.history.length);
    }
    unawaited(store.save());
    changed();
  }

  Future<void> stop() async {
    cancelPairing();
    stopWebShare();
    if (active?.resumeBatch != null && !active!.terminal) {
      _finish(active!, '失败', '服务已关闭，断点已保留');
      _sendingClient?.close(force: true);
    } else {
      cancel();
    }
    running = false;
    _generation++;
    for (final client in _discoveryClients.toList()) {
      client.close(force: true);
    }
    _timer?.cancel();
    _udp?.close();
    _udp = null;
    await _server?.close(force: true);
    await _secureServer?.close(force: true);
    _server = null;
    _secureServer = null;
    running = false;
    changed();
  }
}
