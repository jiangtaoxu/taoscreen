import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(PigeonOptions(
  dartOut: 'lib/taoscreen_engine.dart',
  swiftOut: 'ios/Classes/Messages.swift',
  javaOut: 'android/src/main/java/com/taoscreen/remote/Messages.java',
  javaOptions: JavaOptions(package: 'com.taoscreen.remote'),
))
class IceServer {
  IceServer(this.urls, this.username, this.credential);
  List<String> urls;
  String? username;
  String? credential;
}

@HostApi()
abstract class DesktopEngine {
  void open(String session, String peer, bool control, List<IceServer> servers);
  void answer(String session, String sdp);
  void candidate(String session, String candidate, String? mid, int line);
  void pauseInput(String session, bool paused);
  void close(String session);
}

@FlutterApi()
abstract class DesktopEvents {
  void offer(String session, String sdp, bool restart);
  void candidate(String session, String candidate, String? mid, int line);
  void connected(String session);
  void ended(String session, String reason);
}
