import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/profile/notifier/profile_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _apiBase = 'https://iran-hide-api.emadreza644.workers.dev';
const _tokenKey = 'iran_hide_access_token';
const _emailKey = 'iran_hide_account_email';
const _secureStorage = FlutterSecureStorage();

class IranHideAccountPage extends ConsumerStatefulWidget {
  const IranHideAccountPage({super.key});

  @override
  ConsumerState<IranHideAccountPage> createState() => _IranHideAccountPageState();
}

class _IranHideAccountPageState extends ConsumerState<IranHideAccountPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();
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
  bool _isRegister = false;
  int _synced = 0;

  @override
  void initState() {
    super.initState();
    _restoreSession();
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _confirmPassword.dispose();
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

  Future<void> _restoreSession() async {
    if (mounted) setState(() => _busy = true);
    try {
      final token = await _secureStorage.read(key: _tokenKey);
      final savedEmail = await _secureStorage.read(key: _emailKey);
      if (token == null || token.isEmpty) return;

      final response = await _dio.get<Map<String, dynamic>>(
        '/api/me',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final user = response.data?['user'];
      final email = user is Map && user['email'] is String
          ? user['email'] as String
          : savedEmail;
      if (email == null || email.isEmpty) {
        throw StateError('اطلاعات حساب از سرور معتبر نیست.');
      }
      if (!mounted) return;
      await ref.read(Preferences.iranHideAccessGranted.notifier).update(true);
      if (!mounted) return;
      setState(() {
        _token = token;
        _userEmail = email;
        _email.text = email;
        _message = 'حساب قبلی بازیابی شد.';
      });
    } catch (_) {
      await _secureStorage.delete(key: _tokenKey);
      await _secureStorage.delete(key: _emailKey);
      if (mounted) setState(() => _message = 'نشست قبلی منقضی شده؛ دوباره وارد شو.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _authenticate() async {
    if (_busy) return;
    if (_isRegister && _password.text != _confirmPassword.text) {
      setState(() => _message = 'تکرار رمز عبور با رمز اصلی یکسان نیست.');
      return;
    }
    if (_isRegister && _password.text.length < 12) {
      setState(() => _message = 'رمز عبور باید حداقل ۱۲ کاراکتر باشد.');
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _isRegister ? '/api/app/register' : '/api/app/login',
        data: {'email': _email.text.trim(), 'password': _password.text},
      );
      final data = response.data ?? const <String, dynamic>{};
      final token = data['access_token'];
      final user = data['user'];
      if (token is! String || token.isEmpty || user is! Map || user['email'] is! String) {
        throw StateError('پاسخ احراز هویت سرور معتبر نیست.');
      }

      final email = user['email'] as String;
      await _secureStorage.write(key: _tokenKey, value: token);
      await _secureStorage.write(key: _emailKey, value: email);
      if (!mounted) return;
      setState(() {
        _token = token;
        _userEmail = email;
        _password.clear();
        _confirmPassword.clear();
        _message = _isRegister
            ? 'حساب ساخته شد و ورود انجام شد.'
            : 'ورود موفق بود؛ نشستت روی این دستگاه ذخیره شد.';
      });
      await ref.read(Preferences.iranHideAccessGranted.notifier).update(true);
      if (mounted) context.go('/home');
    } catch (error) {
      if (mounted) setState(() => _message = _errorText(error));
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
      if (mounted) {
        setState(() => _message = added == 0
            ? 'کانفیگ جدیدی برای افزودن نبود. موارد قبلی: $skipped'
            : '$added کانفیگ اضافه شد. موارد قبلی: $skipped');
      }
    } catch (error) {
      if (mounted) setState(() => _message = _errorText(error));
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
        // Revoke may fail offline; local credentials are still removed.
      }
    }
    await _secureStorage.delete(key: _tokenKey);
    await _secureStorage.delete(key: _emailKey);
    await ref.read(Preferences.iranHideAccessGranted.notifier).update(false);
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
                  Row(
                    children: [
                      Icon(Icons.shield_moon_rounded, size: 32, color: theme.colorScheme.primary),
                      const SizedBox(width: 10),
                      Text('IRAN HIDE', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const SizedBox(height: 12),
                  Text('حساب و همگام‌سازی', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(
                    'با حساب IRAN HIDE وارد شو تا کانفیگ‌های ذخیره‌شده‌ات از فضای ابری دریافت و به پروفایل‌های برنامه اضافه شوند.',
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          if (_token == null) ...[
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('ورود'), icon: Icon(Icons.login)),
                ButtonSegment(value: true, label: Text('ثبت‌نام'), icon: Icon(Icons.person_add_alt_1)),
              ],
              selected: {_isRegister},
              onSelectionChanged: _busy
                  ? null
                  : (selection) => setState(() {
                        _isRegister = selection.first;
                        _message = null;
                      }),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      await ref.read(Preferences.iranHideAccessGranted.notifier).update(true);
                      if (context.mounted) context.go('/home');
                    },
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('ادامه بدون حساب'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'ایمیل',
                prefixIcon: Icon(Icons.email_outlined),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: InputDecoration(
                labelText: 'رمز عبور',
                helperText: _isRegister ? 'حداقل ۱۲ کاراکتر' : null,
                prefixIcon: const Icon(Icons.lock_outline),
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _isRegister ? null : _authenticate(),
            ),
            if (_isRegister) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _confirmPassword,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'تکرار رمز عبور',
                  prefixIcon: Icon(Icons.lock_reset_outlined),
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _authenticate(),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _authenticate,
              icon: Icon(_isRegister ? Icons.person_add_alt_1 : Icons.login_rounded),
              label: Text(_isRegister ? 'ساخت حساب' : 'ورود به حساب'),
            ),
          ] else ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(child: Icon(Icons.person_outline)),
              title: Text(_userEmail ?? 'حساب متصل است'),
              subtitle: const Text('نشست حساب روی این دستگاه ذخیره شده است'),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      await ref.read(Preferences.iranHideAccessGranted.notifier).update(true);
                      if (context.mounted) context.go('/home');
                    },
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('ادامه به برنامه'),
            ),
            OutlinedButton.icon(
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
            'رمز عبور ذخیره نمی‌شود؛ فقط توکن نشست در فضای امن سیستم‌عامل نگهداری می‌شود. نشست سرور پس از ۷ روز منقضی می‌شود.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
