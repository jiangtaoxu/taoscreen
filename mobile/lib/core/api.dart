import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:taoscreen_engine/taoscreen_engine.dart';
import 'package:uuid/uuid.dart';

typedef Json = Map<String, dynamic>;
typedef Peer = ({String id, String name});
const official = 'https://taoscreen.xujiangtao.com';
const uuid = Uuid();

class Problem implements Exception {
  final String message;
  const Problem(this.message);
}

Uri serviceOrigin(String address) {
  final u = Uri.tryParse(address.trim());
  if (u == null ||
      u.host.isEmpty ||
      u.userInfo.isNotEmpty ||
      u.hasFragment ||
      u.hasQuery ||
      (u.path.isNotEmpty && u.path != '/') ||
      !(u.scheme == 'https' ||
          (kDebugMode && u.scheme == 'http' && u.host == '127.0.0.1'))) {
    throw const Problem('请输入 HTTPS 服务根地址');
  }
  return Uri.parse(u.origin);
}

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
bool validToken(String token) =>
    RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token) &&
    _encode(base64Url.decode('$token=')) == token;
String _nonce() {
  final rng = Random.secure();
  return _encode(List.generate(32, (_) => rng.nextInt(256)));
}

class Authorization {
  final String provider;
  final String state = _nonce(), verifier = _nonce();
  final Stopwatch age = Stopwatch()..start();
  Authorization(this.provider);
  String get path => '/v1/auth/oauth/$provider';
  String get challenge => _encode(sha256.convert(ascii.encode(verifier)).bytes);
  String code(Uri uri) {
    final q = uri.queryParametersAll;
    if (uri.scheme != 'taoscreen' ||
        uri.authority != 'auth' ||
        uri.path != '/callback' ||
        uri.hasFragment ||
        q.length != 2 ||
        q['state']?.length != 1 ||
        q['state']!.single != state ||
        age.elapsed >= const Duration(minutes: 5) ||
        q['code']?.length != 1 ||
        !validToken(q['code']!.single)) {
      throw const Problem('登录回调无效或已过期，请重新登录');
    }
    return q['code']!.single;
  }
}

class TaoApi {
  final Uri origin;
  final String device;
  final FlutterSecureStorage storage;
  final Dio _http;
  Json? _tokens;
  Future<void>? _refresh;
  bool _closed = false;
  String? get email => _tokens?['email'] as String?;
  static const sessionKey = 'taoscreen.session.v1';

  TaoApi(this.origin, this.device, this.storage)
    : _http = Dio(
        BaseOptions(
          baseUrl: origin.origin,
          followRedirects: false,
          headers: {'Accept-Language': 'zh-CN'},
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 20),
        ),
      );

  Future<Json> _request(String path, {Json? body, bool auth = false}) async {
    final headers = auth ? {'Authorization': 'Bearer ${await access()}'} : null;
    final response = await _http.request(
      path,
      data: body,
      options: Options(method: body == null ? 'GET' : 'POST', headers: headers),
    );
    return response.data == null || response.data == ''
        ? {}
        : response.data as Json;
  }

  Future<Json> providers() async {
    if ((await _request('/health/ready'))['service'] != 'taoscreen') {
      throw const Problem('地址未返回 TaoScreen 服务标识');
    }
    return _request('/v1/auth/providers');
  }

  Json get identity => {
    'device_id': device,
    'device_name': Platform.isIOS ? 'TaoScreen · iOS' : 'TaoScreen · Android',
  };

  Future<void> login(String email, String password) async {
    await _save(
      await _request(
        '/v1/auth/login',
        body: {...identity, 'email': email, 'password': password},
      ),
    );
  }

  Future<Uri> start(Authorization flow) async {
    final result = await _request(
      '${flow.path}/start',
      body: {
        ...identity,
        'state': flow.state,
        'code_challenge': flow.challenge,
      },
    );
    final u = Uri.parse(result['authorization_url']);
    if (u.scheme != origin.scheme ||
        u.origin != origin.origin ||
        u.userInfo.isNotEmpty ||
        u.hasFragment ||
        u.path != '${flow.path}/authorize' ||
        u.queryParameters.length != 1 ||
        u.queryParametersAll['ticket']?.length != 1 ||
        !validToken(u.queryParameters['ticket']!)) {
      throw const Problem('授权地址无效');
    }
    return u;
  }

  Future<void> exchange(Authorization flow, Uri uri) async {
    await _save(
      await _request(
        '${flow.path}/exchange',
        body: {
          'state': flow.state,
          'code': flow.code(uri),
          'code_verifier': flow.verifier,
        },
      ),
    );
  }

  Future<void> _save(Json value) async {
    final name = email ?? value['email'];
    if (_closed ||
        name is! String ||
        name.isEmpty ||
        (_tokens == null && value['device_id'] != device) ||
        !validToken(value['access_token']) ||
        !validToken(value['refresh_token']) ||
        !DateTime.parse(value['access_expires_at']).isAfter(DateTime.now())) {
      throw const Problem('登录凭据无效');
    }
    final next = {
      'email': name,
      'access_token': value['access_token'],
      'refresh_token': value['refresh_token'],
      'access_expires_at': value['access_expires_at'],
    };
    await storage.write(
      key: sessionKey,
      value: jsonEncode({
        'origin': origin.origin,
        'device': device,
        'tokens': next,
      }),
    );
    if (!_closed) _tokens = next;
  }

  static Future<TaoApi?> restore(
    FlutterSecureStorage storage,
    String device,
  ) async {
    final value = await storage.read(key: sessionKey);
    if (value == null) return null;
    final data = jsonDecode(value) as Json;
    if (data['device'] != device) throw const Problem('设备身份已变更，请重新登录');
    return TaoApi(serviceOrigin(data['origin']), device, storage)
      .._tokens = data['tokens'];
  }

  Future<void> _rotate() async {
    await _save(
      await _request(
        '/v1/auth/refresh',
        body: {'refresh_token': _tokens!['refresh_token']},
      ),
    );
  }

  Future<String> access() async {
    if (DateTime.parse(
      _tokens!['access_expires_at'],
    ).isBefore(DateTime.now().add(const Duration(seconds: 30)))) {
      await (_refresh ??= _rotate().whenComplete(() => _refresh = null));
    }
    return _tokens!['access_token'];
  }

  Future<List<Peer>> peers() async {
    final data = await _request('/v1/desktop/peers', auth: true);
    return [
      for (final p in data['peers'] as List)
        if (p['can_host'] == true)
          (id: p['id'] as String, name: p['name'] as String),
    ];
  }

  Future<List<IceServer>> ice() async {
    final data = await _request('/v1/desktop/config', auth: true);
    return [
      for (final v in data['ice_servers'] as List)
        IceServer(
          urls: List<String>.from(v['urls']),
          username: v['username'],
          credential: v['credential'],
        ),
    ];
  }

  Future<WebSocket> signal() async {
    final u = origin.replace(
      scheme: origin.scheme == 'https' ? 'wss' : 'ws',
      path: '/v1/desktop/signal',
      queryParameters: {'role': 'viewer', 'presence': '1'},
    );
    return WebSocket.connect(
      u.toString(),
      headers: {'Authorization': 'Bearer ${await access()}'},
    );
  }

  Future<void> logout() async {
    await _request('/v1/auth/logout', body: {}, auth: true);
  }

  void dispose() {
    _closed = true;
    _http.close(force: true);
  }
}
