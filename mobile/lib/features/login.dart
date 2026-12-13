import 'package:flutter/material.dart';
import '../core/api.dart';

class Login extends StatelessWidget {
  final TextEditingController server, email, password;
  final Json? providers;
  final String? error;
  final bool busy;
  final VoidCallback check, reset, login;
  final ValueChanged<String> oauth;
  const Login({
    super.key,
    required this.server,
    required this.email,
    required this.password,
    required this.providers,
    required this.error,
    required this.busy,
    required this.check,
    required this.reset,
    required this.login,
    required this.oauth,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final social = [
      for (final p in (providers?['providers'] as List? ?? []))
        if (p['enabled'] == true && ['google', 'github'].contains(p['id']))
          p['id'] as String,
    ];
    final local = providers?['password_login'] == true;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(17),
                      child: Image.asset(
                        'assets/logo.png',
                        width: 64,
                        height: 64,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'TaoScreen',
                    style: theme.textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -1,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '从手机或平板连接你的电脑',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 36),
                  if (providers == null) ...[
                    TextField(
                      controller: server,
                      enabled: !busy,
                      autocorrect: false,
                      keyboardType: TextInputType.url,
                      onSubmitted: (_) => check(),
                      decoration: const InputDecoration(
                        labelText: '服务器地址',
                        prefixIcon: Icon(Icons.dns_outlined),
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: busy ? null : check,
                      child: const Text('检查服务器并继续'),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '使用官方服务，或填写自托管的 HTTPS 地址。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ] else ...[
                    Row(
                      children: [
                        Icon(
                          Icons.verified_outlined,
                          size: 20,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            server.text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton(
                          onPressed: busy ? null : reset,
                          child: const Text('更换'),
                        ),
                      ],
                    ),
                    for (final id in social)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: OutlinedButton(
                          onPressed: busy ? null : () => oauth(id),
                          child: Text(
                            id == 'google' ? '使用 Google 登录' : '使用 GitHub 登录',
                          ),
                        ),
                      ),
                    if (local) ...[
                      const SizedBox(height: 16),
                      TextField(
                        controller: email,
                        enabled: !busy,
                        keyboardType: TextInputType.emailAddress,
                        autocorrect: false,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(
                          labelText: '邮箱',
                          prefixIcon: Icon(Icons.mail_outline),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: password,
                        enabled: !busy,
                        obscureText: true,
                        autocorrect: false,
                        onSubmitted: (_) => login(),
                        decoration: const InputDecoration(
                          labelText: '密码',
                          prefixIcon: Icon(Icons.lock_outline),
                        ),
                      ),
                      const SizedBox(height: 18),
                      FilledButton(
                        onPressed: busy ? null : login,
                        child: const Text('登录'),
                      ),
                    ] else if (social.isEmpty)
                      const Text('服务端未启用支持的登录方式'),
                  ],
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(
                        error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 16),
                      child: LinearProgressIndicator(),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
