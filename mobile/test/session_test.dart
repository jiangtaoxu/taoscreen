import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taoscreen_engine/taoscreen_engine.dart';
import 'package:taoscreen_mobile/core/api.dart';
import 'package:taoscreen_mobile/core/session.dart';

class TestEngine extends DesktopEngine {
  final calls = <String>[];
  @override
  Future<void> open(
    String session,
    String peer,
    bool control,
    List<IceServer> servers,
  ) async {
    calls.add('open $peer $control ${servers.single.urls.single}');
  }

  @override
  Future<void> answer(String session, String sdp) async {
    calls.add('answer $sdp');
  }

  @override
  Future<void> candidate(
    String session,
    String candidate,
    String? mid,
    int line,
  ) async {
    calls.add('ice $candidate $mid $line');
  }

  @override
  Future<void> pauseInput(String session, bool paused) async {
    calls.add('pause $paused');
  }

  @override
  Future<void> close(String session) async {
    calls.add('close');
  }
}

Future<void> until(bool Function() ready) async {
  final watch = Stopwatch()..start();
  while (!ready()) {
    if (watch.elapsed > const Duration(seconds: 5)) fail('等待测试事件超时');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('限制服务根地址，调试包仅放行本地回环 HTTP', () {
    expect(
      serviceOrigin('https://example.test:8443/').origin,
      'https://example.test:8443',
    );
    for (final url in [
      'http://example.test',
      'https://user@example.test',
      'https://example.test/api',
      'https://example.test?x=1',
      'https://example.test#test',
    ]) {
      expect(() => serviceOrigin(url), throwsA(isA<Problem>()));
    }
  });
  test('PKCE 回调严格校验来源、状态和授权码', () {
    final flow = Authorization('github');
    final code = Authorization('google').state;
    final valid = 'taoscreen://auth/callback?state=${flow.state}&code=$code';
    expect(flow.code(Uri.parse(valid)), code);
    expect(flow.challenge, isNot(flow.verifier));
    for (final invalid in [
      valid.replaceFirst('auth', 'other'),
      valid.replaceFirst(flow.state, code),
      '$valid&code=$code',
      valid.substring(0, valid.length - 1),
    ]) {
      expect(() => flow.code(Uri.parse(invalid)), throwsA(isA<Problem>()));
    }
  });

  test('本地信令验证设备角色、邀请方向、恢复令牌和延迟到达的原生事件', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    FlutterSecureStorage.setMockInitialValues({});
    const storage = FlutterSecureStorage();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = TaoApi(
      serviceOrigin('http://127.0.0.1:${server.port}'),
      uuid.v4(),
      storage,
    );
    final engine = TestEngine();
    final viewer = Viewer(api, () => fail('意外退出'), engine: engine);
    final peer = uuid.v4();
    final received = <Json>[];
    final sockets = <WebSocket>[];
    final access = Authorization('github').state;
    int rotations = 0;
    addTearDown(() async {
      viewer.dispose();
      api.dispose();
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });
    server.listen((r) async {
      final path = r.uri.path;
      if (path.startsWith('/v1/desktop/')) {
        expect(r.headers.value('authorization'), 'Bearer $access');
      }
      if (path.endsWith('/signal')) {
        expect(r.uri.queryParameters, {'role': 'viewer', 'presence': '1'});
        final ws = await WebSocketTransformer.upgrade(r);
        sockets.add(ws);
        ws.listen((m) => received.add(jsonDecode(m) as Json));
        ws.add(
          jsonEncode({
            'type': 'hello',
            'payload': {'keepalive': true, 'resume': true},
          }),
        );
        return;
      }
      Json response;
      switch (path) {
        case '/health/ready':
          response = {'service': 'taoscreen'};
        case '/v1/auth/providers':
          response = {'password_login': true};
        case '/v1/auth/login':
        case '/v1/auth/refresh':
          if (path.endsWith('refresh')) rotations++;
          response = {
            'email': 'test@example.test',
            'device_id': api.device,
            'access_token': access,
            'refresh_token': Authorization('google').state,
            'access_expires_at': DateTime.now()
                .toUtc()
                .add(Duration(seconds: rotations == 0 ? 20 : 600))
                .toIso8601String(),
          };
        case '/v1/desktop/peers':
          response = {
            'peers': [
              {'id': peer, 'name': 'Mac', 'can_host': true},
              {'id': uuid.v4(), 'name': 'phone', 'can_host': false},
              {'id': uuid.v4(), 'name': 'unknown'},
            ],
          };
        case '/v1/desktop/config':
          response = {
            'ice_servers': [
              {
                'urls': ['stun:example.test'],
              },
            ],
          };
        default:
          fail('未知请求 $path');
      }
      await r.drain<void>();
      r.response.headers.contentType = ContentType.json;
      r.response.write(jsonEncode(response));
      await r.response.close();
    });
    await api.providers();
    await api.login('test@example.test', 'test');
    await Future.wait([api.access(), api.access()]);
    expect(rotations, 1);
    final restored = await TaoApi.restore(storage, api.device);
    expect(restored?.email, 'test@example.test');
    restored!.dispose();
    await viewer.start();
    await until(() => viewer.peers.isNotEmpty);
    expect(viewer.peers.single.name, 'Mac');
    viewer.quality = Quality.smooth;
    await viewer.connect(viewer.peers.single);
    await until(() => received.isNotEmpty);
    final sid = received.single['id'] as String;
    expect(received.single['payload']['videoPreset'], 'smooth');
    void emit(String type, {String? from, Json? payload}) => sockets.last.add(
      jsonEncode({
        'type': type,
        'id': sid,
        'from': from ?? peer,
        'payload': payload,
      }),
    );
    emit('accept', from: uuid.v4(), payload: {'control': true});
    emit('accept', payload: {'control': false});
    emit('accept', payload: {'control': true});
    await until(() => engine.calls.isNotEmpty);
    expect(engine.calls, ['open Mac false stun:example.test']);
    viewer.offer(sid, 'local', false);
    emit('answer', payload: {'sdp': 'remote'});
    emit('candidate', payload: {'candidate': 'c', 'line': 0, 'mid': 'video'});
    await until(() => engine.calls.length == 3);
    expect(engine.calls.last, 'ice c video 0');
    viewer.connected(sid);
    emit('heartbeat');
    await until(() => received.last['type'] == 'keepalive');
    await sockets.first.close();
    await until(() => engine.calls.last == 'pause true');
    viewer.candidate(sid, 'queued', 'video', 0);
    await until(() => received.last['type'] == 'resume');
    final token = received.last['payload']['resume_token'];
    emit('resumed', payload: {'resume_token': uuid.v4()});
    emit('resumed', payload: {'resume_token': token});
    await until(() => received.last['type'] == 'candidate');
    expect(received.last['payload']['candidate'], 'queued');
    expect(engine.calls.last, 'pause false');
    expect(received.where((e) => e['type'] == 'invite'), hasLength(1));
    viewer.ended(uuid.v4(), '过期回调');
    expect(viewer.call?.id, sid);
    emit('end');
    await until(() => viewer.call == null);
    expect(engine.calls.last, 'close');
  });
}
