import 'dart:async';
import 'package:app_links/app_links.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';
import 'core/api.dart';
import 'core/session.dart';
import 'features/devices.dart';
import 'features/login.dart';

void main() => runApp(const ProviderScope(child: TaoScreen()));

final vault = Provider((ref) => const FlutterSecureStorage());

class TaoScreen extends StatelessWidget {
  const TaoScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final colors =
        ColorScheme.fromSeed(
          seedColor: const Color(0xff007963),
          brightness: Brightness.dark,
        ).copyWith(
          primary: const Color(0xff65e0c1),
          onPrimary: const Color(0xff052d27),
          surface: const Color(0xff101919),
        );
    return MaterialApp(
      title: 'TaoScreen',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: colors,
        scaffoldBackgroundColor: colors.surface,
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xff1c2929),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 52),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 50),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      ),
      home: const Home(),
    );
  }
}

class Home extends ConsumerStatefulWidget {
  const Home({super.key});
  @override
  ConsumerState<Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<Home> with WidgetsBindingObserver {
  final server = TextEditingController(text: official);
  final email = TextEditingController(), password = TextEditingController();
  late final storage = ref.read(vault);
  StreamSubscription<Uri>? links;
  String? device, error;
  TaoApi? api;
  Json? providers;
  Viewer? viewer;
  Authorization? pending;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    links = AppLinks().uriLinkStream.listen((uri) {
      final flow = pending;
      if (flow == null || flow.state != uri.queryParameters['state']) return;
      pending = null;
      run(() async {
        await api!.exchange(flow, uri);
        enter();
      });
    });
    run(restore);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android 进入原生 Activity 也会暂停 Flutter，此时授权已经完成。
    if (state == AppLifecycleState.paused) viewer?.cancelInvitation();
  }

  Future<void> restore() async {
    final id = await storage.read(key: 'device') ?? uuid.v4();
    await storage.write(key: 'device', value: id);
    device = id;
    api = await TaoApi.restore(storage, id);
    if (api != null) {
      server.text = api!.origin.origin;
      enter();
    }
  }

  void enter() {
    if (!mounted) return;
    password.clear();
    viewer = Viewer(api!, () => logout(expired: true))..start();
  }

  Future<void> logout({bool expired = false}) async {
    final old = viewer;
    if (old == null) return;
    old.dispose();
    setState(() {
      viewer = null;
      busy = true;
      providers = null;
    });
    var reason = expired ? '登录已失效，请重新登录' : null;
    try {
      if (!expired) await api!.logout();
    } catch (_) {
      reason = '未能通知服务端，本机已退出';
    }
    api!.dispose();
    api = null;
    try {
      await storage.delete(key: TaoApi.sessionKey);
    } catch (_) {
      reason = '本机凭据清理失败，请检查安全存储';
    }
    if (mounted) {
      setState(() {
        busy = false;
        error = reason;
      });
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on Problem catch (e) {
      error = e.message;
    } on DioException catch (e) {
      final data = e.response?.data;
      error = data is Json && data['message'] is String
          ? data['message']
          : '服务请求失败，请检查地址和网络';
    } catch (_) {
      error = '操作失败，请检查服务配置和设备安全存储';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> check() async {
    if (device == null) {
      await restore();
      if (api != null) return;
    }
    api?.dispose();
    api = TaoApi(serviceOrigin(server.text), device!, storage);
    providers = await api!.providers();
  }

  Future<void> oauth(String provider) async {
    final flow = Authorization(provider);
    final url = await api!.start(flow);
    pending = flow;
    if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
      pending = null;
      throw const Problem('无法打开系统浏览器');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (viewer != null) return Devices(viewer: viewer!, logout: logout);
    return Login(
      server: server,
      email: email,
      password: password,
      providers: providers,
      error: error,
      busy: busy,
      check: () => run(check),
      reset: () => setState(() {
        pending = null;
        providers = null;
        password.clear();
        error = null;
      }),
      oauth: (id) => run(() => oauth(id)),
      login: () => run(() async {
        pending = null;
        if (email.text.trim().isEmpty || password.text.isEmpty) {
          throw const Problem('请输入邮箱和密码');
        }
        await api!.login(email.text.trim(), password.text);
        enter();
      }),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    links?.cancel();
    viewer?.dispose();
    api?.dispose();
    server.dispose();
    email.dispose();
    password.dispose();
    super.dispose();
  }
}
