import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taoscreen_mobile/core/api.dart';
import 'package:taoscreen_mobile/core/session.dart';
import 'package:taoscreen_mobile/features/login.dart';
import 'package:taoscreen_mobile/features/devices.dart';

class LocalApi extends TaoApi {
  LocalApi()
    : super(Uri.parse(official), uuid.v4(), const FlutterSecureStorage());
  @override
  String get email => 'mobile@example.test';
}

void main() {
  testWidgets('小屏登录页只显示服务端已启用的方式', (tester) async {
    tester.view.physicalSize = const Size(320, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = TextEditingController(text: official);
    final email = TextEditingController(), password = TextEditingController();
    addTearDown(() {
      server.dispose();
      email.dispose();
      password.dispose();
    });
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Login(
          server: server,
          email: email,
          password: password,
          error: null,
          busy: false,
          providers: const {
            'providers': [
              {'id': 'google', 'enabled': true},
              {'id': 'github', 'enabled': false},
            ],
          },
          reset: () {},
          check: () {},
          login: () {},
          oauth: (id) => selected = id,
        ),
      ),
    );
    expect(find.text('使用 GitHub 登录'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('使用 Google 登录'));
    expect(selected, 'google');
  });
  testWidgets('横屏状态下仍可以切换连接画质', (tester) async {
    tester.view.physicalSize = const Size(640, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = LocalApi();
    final viewer = Viewer(api, () {})
      ..online = true
      ..peers = [(id: uuid.v4(), name: '测试电脑')];
    addTearDown(() {
      viewer.dispose();
      api.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Devices(viewer: viewer, logout: () {}),
      ),
    );
    expect(find.text('测试电脑'), findsOneWidget);
    final field = find.text(Quality.standard.title);
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.tap(find.text(Quality.smooth.title).last);
    await tester.pumpAndSettle();
    expect(viewer.quality, Quality.smooth);
  });
}
