import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'models.dart';
import 'web_page.dart';

/// Explicit, revocable LAN sharing. Tokens are never stored on disk.
class WebShare {
  String? token;
  DateTime? expires;
  List<File> files = [];
  final Set<String> sessions = {};
  int downloads = 0;
  bool get enabled => token != null && DateTime.now().isBefore(expires!);
  void start(List<File> selection) {
    if (selection.length > 200) throw const FormatException('最多分享 200 个文件');
    token = newId();
    expires = DateTime.now().add(const Duration(hours: 1));
    files = List.of(selection);
    sessions.clear();
  }

  void stop() {
    token = null;
    files = [];
    sessions.clear();
  }

  String link(String host, int port) => 'http://$host:$port/web#$token';
  Future<void> handle(
    HttpRequest request,
    String name,
    Future<void> Function(String) receive,
    void Function() changed,
  ) async {
    final response = request.response;
    response.headers.set('Cache-Control', 'no-store');
    response.headers.set('Referrer-Policy', 'no-referrer');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
    );
    // Reject cross-origin browser requests; no CORS access is granted.
    final origin = request.headers.value('origin');
    if (origin != null && origin != 'http://${request.headers.host}') {
      response.statusCode = 403;
      await response.close();
      return;
    }
    final route = request.uri.path;
    if (route == '/web' && request.method == 'GET') {
      response.headers.contentType = ContentType.html;
      response.write(webPage);
      await response.close();
      return;
    }
    final key =
        request.headers.value('X-Neighbor-Key') ??
        (route == '/web/download' ? request.uri.queryParameters['key'] : null);
    if (!enabled || key != token) {
      response.statusCode = 403;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode({'error': '分享已关闭、过期或访问码不正确，请重新扫码'}));
      await response.close();
      return;
    }
    if (route == '/web/files' && request.method == 'GET') {
      final listing = <Map<String, dynamic>>[];
      for (var i = 0; i < files.length; i++) {
        if (await files[i].exists()) {
          listing.add({
            'id': i,
            'name': p.basename(files[i].path),
            'size': await files[i].length(),
          });
        }
      }
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode({'name': name, 'files': listing}));
      await response.close();
      return;
    }
    if (route == '/web/download' && request.method == 'GET') {
      final index = int.tryParse(request.uri.queryParameters['id'] ?? '');
      if (index == null ||
          index < 0 ||
          index >= files.length ||
          !await files[index].exists()) {
        response.statusCode = 404;
        await response.close();
        return;
      }
      final file = files[index], currentToken = token;
      response.headers.contentType = ContentType.binary;
      response.headers.set(
        'Content-Disposition',
        "attachment; filename=\"download\"; filename*=UTF-8''${Uri.encodeComponent(p.basename(file.path))}",
      );
      response.contentLength = await file.length();
      downloads++;
      changed();
      try {
        await response.addStream(
          file.openRead().map((chunk) {
            if (!enabled || token != currentToken) {
              throw const HttpException('分享已结束');
            }
            return chunk;
          }),
        );
        await response.close();
      } finally {
        downloads--;
        changed();
      }
      return;
    }
    await receive(route);
  }
}
