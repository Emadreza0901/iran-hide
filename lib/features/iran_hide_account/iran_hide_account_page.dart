import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/profile/notifier/profile_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _apiBase = 'https://iran-hide-api.emadreza644.workers.dev';

class IranHideAccountPage extends ConsumerStatefulWidget {
  const IranHideAccountPage({super.key});

  @override
  ConsumerState<IranHideAccountPage> createState() => _IranHideAccountPageState();
}

class _IranHideAccountPageState extends ConsumerState<IranHideAccountPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _dio = Dio(BaseOptions(
    baseUrl: _apiBase,
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
    headers: const {'Accept': 'application/json'},
  ));

  String? _token;
  String? _userEmail;
  String? _message;
  bool _busy = false;
  int _synced = 0;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _dio.close();
    super.dispose();
  }

  String _errorText(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['error'] is String) return data['error'] as String;
      return error.message ?? 'ارتباط با سرور برقرار نشد.';
    }
    return error.toString();
  }

  Future<void> _login() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/app/login',
        data: {'email': _email.text.trim(), 'password': _password.text},
      );
      final data = response.data ?? const <String, dynamic>{};
      final token = data['access_token'];
      final user = data['user'];
      if (token is! String || token.isEmpty || user is! Map || user['email'] is! String) {
        throw StateError('پاسخ ورود سرور معتبر نیست.');
      }
      setState(() {
        _token = token;
        _userEmail = user['email'] as String;
        _message = 'ورود موفق بود. حالا می‌توانی کانفیگ‌ها را همگام کنی.';
      });
    } catch (error) {
      setState(() => _message = _errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sync() async {
    final token = _token;
    if (token == null || _busy) return;
    setState(() {
      _busy = true;
      _message = 'در حال دریافت کانفیگ‌ها...';
      _synced = 0;
    });
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/configs',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final raw = response.data?['configurations'];
      if (raw is! List) throw StateError('ساختار پاسخ کانفیگ‌ها معتبر نیست.');

      final prefs = await ref.read(sharedPreferencesProvider.future);
      final userKey = 'iran-hide-synced-${_userEmail ?? 'account'}';
      final imported = (prefs.getStringList(userKey) ?? <String>[]).toSet();
      var added = 0;
      var skipped = 0;

      for (final item in raw) {
        if (item is! Map) continue;
        final id = item['id'];
        final name = item['name'];
        final config = item['config_data'];
        if (id is! String || name is! String || config is! String || config.trim().isEmpty) continue;
        if (imported.contains(id)) {
          skipped++;
          continue;
        }

        if (ref.read(addProfileNotifierProvider).isLoading) {
          throw StateError('افزودن پروفایل دیگری در حال انجام است؛ کمی بعد دوباره همگام‌سازی کن.');
        }
        await ref.read(addProfileNotifierProvider.notifier).addClipboard(config, name: name);
        final result = ref.read(addProfileNotifierProvider);
        if (result.hasError) {
          throw StateError('افزودن «$name» ناموفق بود: ${result.error}');
        }
        imported.add(id);
        await prefs.setStringList(userKey, imported.toList());
        added++;
        if (mounted) setState(() => _synced = added);
      }

      await prefs.setStringList(userKey, imported.toList());
      setState(() => _message = added == 0
          ? 'کانفیگ جدیدی برای افزودن نبود. موارد قبلی: $skipped'
          : '$added کانفیگ اضافه شد. موارد قبلی: $skipped');
    } catch (error) {
      setState(() => _message = _errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logout() async {
    final token = _token;
    if (token != null) {
      try {
        await _dio.post<void>(
          '/api/logout',
          options: Options(headers: {'Authorization': 'Bearer $token'}),
        );
      } catch (_) {
        // The local session is cleared even when the network is unavailable.
      }
    }
    if (!mounted) return;
    setState(() {
      _token = null;
      _userEmail = null;
      _message = 'از حساب خارج شدی.';
      _synced = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('حساب IRAN HIDE')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.cloud_sync_rounded, size: 34),
                  const SizedBox(height: 12),
                  Text('همگام‌سازی کانفیگ‌ها', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(
                    'با حساب سایت وارد شو تا کانفیگ‌های ذخیره‌شده‌ات از فضای ابری دریافت و با سیستم اصلی پروفایل‌های Hiddify وارد شوند.',
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          if (_token == null) ...[
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'ایمیل حساب',
                prefixIcon: Icon(Icons.email_outlined),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'رمز عبور',
                prefixIcon: Icon(Icons.lock_outline),
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _login(),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _login,
              icon: const Icon(Icons.login_rounded),
              label: const Text('ورود به حساب'),
            ),
          ] else ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(child: Icon(Icons.person_outline)),
              title: Text(_userEmail ?? 'حساب متصل است'),
              subtitle: const Text('اتصال به حساب IRAN HIDE برقرار است'),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busy ? null : _sync,
              icon: const Icon(Icons.sync_rounded),
              label: const Text('همگام‌سازی کانفیگ‌ها'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _logout,
              icon: const Icon(Icons.logout_rounded),
              label: const Text('خروج از حساب'),
            ),
          ],
          if (_busy) ...[
            const SizedBox(height: 18),
            const LinearProgressIndicator(),
            if (_synced > 0) Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('افزوده‌شده: $_synced'),
            ),
          ],
          if (_message != null) ...[
            const SizedBox(height: 16),
            Text(_message!, style: theme.textTheme.bodyMedium),
          ],
          const SizedBox(height: 18),
          Text(
            'نکته: نشست ورود فعلاً تا زمان بسته‌شدن برنامه در حافظه می‌ماند؛ برای امنیت، رمز عبور ذخیره نمی‌شود.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
