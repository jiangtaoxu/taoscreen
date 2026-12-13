import 'package:flutter/material.dart';
import '../core/session.dart';

class Devices extends StatefulWidget {
  final Viewer viewer;
  final VoidCallback logout;
  const Devices({super.key, required this.viewer, required this.logout});
  @override
  State<Devices> createState() => _DevicesState();
}

class _DevicesState extends State<Devices> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final v = widget.viewer;
    return ListenableBuilder(
      listenable: v,
      builder: (context, _) {
        final c = v.call;
        final idle = c == null && !v.preparing;
        return Scaffold(
          appBar: AppBar(
            title: const Text(
              'TaoScreen',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            actions: [
              IconButton(
                tooltip: '刷新设备',
                onPressed: idle ? (v.online ? v.refresh : v.start) : null,
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: '退出账号',
                onPressed: idle ? widget.logout : null,
                icon: const Icon(Icons.logout),
              ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: RefreshIndicator(
                  onRefresh: () async {
                    if (idle) await (v.online ? v.refresh() : v.start());
                  },
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(20),
                    children: [
                      Text(v.api.email!, style: theme.textTheme.titleMedium),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(
                            Icons.circle,
                            size: 9,
                            color: v.online ? colors.primary : colors.outline,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${v.status} · ${v.api.origin.host}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 30),
                      Text(
                        '在线电脑',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (v.notice != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            v.notice!,
                            style: TextStyle(color: colors.tertiary),
                          ),
                        ),
                      if (!idle) ...[
                        const LinearProgressIndicator(),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(c?.peer.name ?? '正在读取连接配置…'),
                          subtitle: c == null
                              ? null
                              : Text(c.accepted ? '正在建立远程会话…' : '等待对方确认…'),
                          trailing: c == null
                              ? null
                              : TextButton(
                                  onPressed: () => v.end('已取消连接'),
                                  child: const Text('取消'),
                                ),
                        ),
                      ],
                      if (v.peers.isEmpty && v.online)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 48),
                          child: Column(
                            children: [
                              Icon(Icons.desktop_windows_outlined, size: 52),
                              SizedBox(height: 16),
                              Text('暂无可连接的电脑'),
                              SizedBox(height: 8),
                              Text(
                                '请在电脑上登录同一账号并开启远程桌面。',
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      for (final peer in v.peers)
                        Card(
                          margin: const EdgeInsets.only(bottom: 12),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.desktop_mac_outlined,
                                  size: 30,
                                  color: colors.primary,
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Text(
                                    peer.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleMedium,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  onPressed: idle
                                      ? () => v.connect(peer)
                                      : null,
                                  child: const Text('连接'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: 14),
                      DropdownButtonFormField<Quality>(
                        initialValue: v.quality,
                        decoration: const InputDecoration(
                          labelText: '连接画质',
                          prefixIcon: Icon(Icons.tune),
                        ),
                        items: [
                          for (final q in Quality.values)
                            DropdownMenuItem(value: q, child: Text(q.title)),
                        ],
                        onChanged: idle
                            ? (q) => setState(() => v.quality = q!)
                            : null,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '画质以被控电脑实际支持的配置为准。切到后台会结束远程会话。',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
