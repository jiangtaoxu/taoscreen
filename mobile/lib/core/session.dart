import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:taoscreen_engine/taoscreen_engine.dart';
import 'api.dart';

enum Quality {
  economy('省流 · 720p 15 帧'),
  standard('标准 · 1080p 30 帧'),
  smooth('流畅 · 1080p 60 帧'),
  high('高清 · 1440p 30 帧'),
  ultra('超清 · 4K 30 帧');

  final String title;
  const Quality(this.title);
}

class Call {
  final Peer peer;
  final String id = uuid.v4();
  final List<IceServer> servers;
  bool accepted = false, connected = false;
  String? resumeToken;
  final queue = <Json>[];
  Call(this.peer, this.servers);
  bool matches(Json event) =>
      event['id']?.toString().toLowerCase() == id &&
      (event['type'] == 'error' ||
          event['from']?.toString().toLowerCase() == peer.id.toLowerCase());
}

class Viewer extends ChangeNotifier implements DesktopEvents {
  final TaoApi api;
  final DesktopEngine engine;
  final VoidCallback expired;
  Viewer(this.api, this.expired, {DesktopEngine? engine})
    : engine = engine ?? DesktopEngine();

  WebSocket? _socket;
  Call? call;
  List<Peer> peers = [];
  String status = '正在连接信令服务…';
  String? notice;
  bool online = false, preparing = false, _disposed = false;
  bool _keepalive = false, _canResume = false;
  Timer? _deadline, _retry, _handshake, _poll;
  int _generation = 0, _revision = 0, _failures = 0;
  bool get recovering => call?.connected == true && _deadline != null;
  Quality quality = Quality.standard;

  void _show(String message) {
    if (_disposed) return;
    status = message;
    notifyListeners();
  }

  Future<void> start() async {
    if (_disposed || _socket != null) return;
    DesktopEvents.setUp(this);
    _retry?.cancel();
    final generation = ++_generation;
    _handshake?.cancel();
    _handshake = Timer(const Duration(seconds: 20), () => _lost(generation));
    try {
      final socket = await api.signal();
      if (_disposed || generation != _generation) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.listen(
        (data) {
          if (generation != _generation) return;
          try {
            _receive(jsonDecode(data as String) as Json);
          } catch (_) {
            _lost(generation);
          }
        },
        onError: (_) => _lost(generation),
        onDone: () {
          if (generation != _generation) return;
          if (socket.closeCode == 4001) {
            expired();
            return;
          }
          _lost(generation);
        },
      );
    } catch (e) {
      if (generation != _generation) return;
      if (_unauthorized(e)) return;
      _lost(generation);
    }
  }

  bool _unauthorized(Object e) {
    if ((e is DioException && e.response?.statusCode == 401) ||
        (e is WebSocketException && e.httpStatusCode == 401)) {
      expired();
      return true;
    }
    return false;
  }

  void _resetSocket() {
    _generation++;
    _revision++;
    _handshake?.cancel();
    _poll?.cancel();
    _retry?.cancel();
    online = false;
    peers = [];
    final socket = _socket;
    _socket = null;
    socket?.close();
  }

  void _lost(int generation) {
    if (_disposed || generation != _generation) return;
    _resetSocket();
    final c = call;
    if (c != null) {
      if (c.connected && _canResume) {
        if (!recovering) {
          _arm(60, '未能在一分钟内恢复原会话');
          _native(c, engine.pauseInput(c.id, true));
        }
        c.resumeToken = null;
      } else {
        end('连接已中断', tell: false);
      }
    }
    _show(recovering ? '正在恢复原会话…' : '信令离线，正在重连…');
    _retry = Timer(Duration(seconds: 1 << _failures.clamp(0, 3)), start);
    _failures++;
  }

  void _send(String type, String id, String to, [Json? payload]) {
    if (!online) return;
    _socket!.add(
      jsonEncode({'type': type, 'id': id, 'to': to, 'payload': ?payload}),
    );
  }

  Future<void> refresh() async {
    if (!online || call != null) return;
    final rev = ++_revision;
    try {
      final devices = await api.peers();
      if (rev != _revision || call != null) return;
      peers = devices;
      _show('已连接');
    } catch (e) {
      if (rev != _revision || _unauthorized(e)) return;
      peers = [];
      _show('设备列表读取失败，请刷新');
    }
  }

  int _invitation = 0;
  void cancelInvitation() {
    _invitation++;
    if (call?.accepted == false) end('已取消连接邀请');
  }

  Future<void> connect(Peer peer) async {
    if (!online || preparing || call != null || !peers.contains(peer)) return;
    final generation = _generation;
    final request = ++_invitation;
    preparing = true;
    notice = null;
    notifyListeners();
    try {
      final servers = await api.ice();
      if (request != _invitation ||
          generation != _generation ||
          !peers.contains(peer)) {
        return;
      }
      final c = Call(peer, servers);
      call = c;
      _send('invite', c.id, peer.id, {'videoPreset': quality.name});
      _arm(60, '等待对方确认超时');
    } catch (e) {
      if (generation == _generation && !_unauthorized(e)) notice = '无法读取媒体连接配置';
    } finally {
      preparing = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _arm(int seconds, String reason) {
    _deadline?.cancel();
    _deadline = Timer(Duration(seconds: seconds), () => end(reason));
  }

  void _disarm() {
    _deadline?.cancel();
    _deadline = null;
  }

  void _receive(Json msg) {
    final type = msg['type'];
    final p = msg['payload'] as Json? ?? {};
    final c = call;
    if (type == 'session_revoked') {
      expired();
      return;
    }
    if (type == 'hello') {
      if (online) return;
      _handshake?.cancel();
      _keepalive = p['keepalive'] == true;
      _canResume = p['resume'] == true;
      online = true;
      _failures = 0;
      _poll = Timer.periodic(const Duration(minutes: 1), (_) => refresh());
      if (c != null && recovering) {
        if (!_canResume) {
          end('服务端不支持恢复原会话');
          return;
        }
        c.resumeToken = uuid.v4();
        _send('resume', c.id, c.peer.id, {'resume_token': c.resumeToken});
      } else {
        _show('已连接');
        refresh();
      }
      return;
    }
    if (!online) return;
    if (type == 'peers_changed') {
      refresh();
      return;
    }
    if (type == 'invite') {
      _send('reject', msg['id'], msg['from'], {'message': '移动端仅支持控制电脑'});
      return;
    }
    if (c == null) return;
    if (type == 'heartbeat') {
      if (_keepalive && c.connected && !recovering) {
        _send('keepalive', c.id, c.peer.id);
      }
      return;
    }
    if (!c.matches(msg)) return;
    switch (type) {
      case 'accept':
        if (c.accepted) return;
        c.accepted = true;
        _arm(40, '媒体协商超时');
        _native(
          c,
          engine.open(c.id, c.peer.name, p['control'] == true, c.servers),
        );
        notifyListeners();
      case 'answer':
        if (c.accepted && !recovering) {
          _native(c, engine.answer(c.id, p['sdp']));
        }
      case 'candidate':
        if (c.accepted && !recovering) {
          _native(
            c,
            engine.candidate(c.id, p['candidate'], p['mid'], p['line']),
          );
        }
      case 'resumed':
        if (!recovering ||
            c.resumeToken == null ||
            c.resumeToken != p['resume_token']) {
          return;
        }
        _disarm();
        c.resumeToken = null;
        for (final event in c.queue) {
          _send(event['type'], c.id, c.peer.id, event['payload']);
        }
        c.queue.clear();
        _native(c, engine.pauseInput(c.id, false));
        _show('已连接');
      case 'end':
      case 'reject':
      case 'error':
        end(
          p['message'] ?? (type == 'reject' ? '对方拒绝了连接' : '远程会话已结束'),
          tell: false,
        );
    }
  }

  Future<void> _native(Call c, Future<void> action) async {
    try {
      await action;
    } catch (_) {
      if (call == c) end('原生远程引擎不可用');
    }
  }

  void _relay(String session, String type, Json payload) {
    final c = call;
    if (c == null || c.id != session || !c.accepted) return;
    if (recovering) {
      if (c.queue.length >= 256) {
        end('暂存的连接消息过多');
        return;
      }
      c.queue.add({'type': type, 'payload': payload});
    } else {
      _send(type, c.id, c.peer.id, payload);
    }
  }

  @override
  void offer(String session, String sdp, bool restart) =>
      _relay(session, 'offer', {'sdp': sdp, 'iceRestart': restart});
  @override
  void candidate(String session, String candidate, String? mid, int line) =>
      _relay(session, 'candidate', {
        'candidate': candidate,
        'mid': mid,
        'line': line,
      });
  @override
  void connected(String session) {
    final c = call;
    if (c == null || c.id != session || !c.accepted || c.connected) return;
    _disarm();
    c.connected = true;
    notifyListeners();
  }

  @override
  void ended(String session, String reason) {
    if (call?.id == session) end(reason);
  }

  void end(String reason, {bool tell = true}) {
    final c = call;
    if (c == null) return;
    _disarm();
    call = null;
    if (tell) _send('end', c.id, c.peer.id);
    if (c.accepted) _native(c, engine.close(c.id));
    notice = reason;
    if (!_disposed) {
      notifyListeners();
      refresh();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    end('');
    _resetSocket();
    DesktopEvents.setUp(null);
    super.dispose();
  }
}
