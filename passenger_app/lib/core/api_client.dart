import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AppConfig {
  static const String djangoApiUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://20.80.12.165.sslip.io/api',
  );

  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://ysbzanjtxupihkwtqigc.supabase.co',
  );

  static const String supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: 'sb_publishable_j1L7qfjdZEZCsa8LCnjceA_YN6ORFCU',
  );

  static const String oauthRedirectUrl =
      'io.redtransporte.rural://login-callback/';
}

String normalizeSvPhone(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith('+')) return trimmed;
  return '+503 $trimmed';
}

class PassengerApiClient {
  static const _kPhone = 'user_phone';
  static const _kName = 'user_name';
  static const _kUserId = 'user_id';

  static String? _testAccessToken;
  static bool _testMode = false;

  @visibleForTesting
  static void enableTestSession({String? accessToken}) {
    _testMode = true;
    _testAccessToken = accessToken;
  }

  @visibleForTesting
  static void disableTestSession() {
    _testMode = false;
    _testAccessToken = null;
  }

  static String? currentAccessToken() {
    if (_testMode) return _testAccessToken;
    try {
      return Supabase.instance.client.auth.currentSession?.accessToken;
    } catch (_) {
      return null;
    }
  }

  static bool hasSupabaseSession() {
    final token = currentAccessToken();
    return token != null && token.isNotEmpty;
  }

  static Future<void> saveProfileCache({
    required int userId,
    required String phone,
    required String fullName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kUserId, userId);
    await prefs.setString(_kPhone, phone);
    await prefs.setString(_kName, fullName);
  }

  static Future<Map<String, dynamic>?> loadProfileCache() async {
    final prefs = await SharedPreferences.getInstance();
    final phone = prefs.getString(_kPhone);
    final name = prefs.getString(_kName);
    if (phone == null || name == null) return null;
    return {
      'user_id': prefs.getInt(_kUserId),
      'phone': phone,
      'full_name': name,
    };
  }

  static Future<void> clearSession() async {
    if (!_testMode) {
      try {
        await Supabase.instance.client.auth.signOut();
      } catch (_) {}
    } else {
      _testAccessToken = null;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kPhone);
    await prefs.remove(_kName);
    await prefs.remove(_kUserId);
  }

  static Future<bool> _refreshSupabaseSession() async {
    if (_testMode) return false;
    try {
      final res = await Supabase.instance.client.auth.refreshSession();
      return res.session?.accessToken.isNotEmpty ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<http.Response> get(
    String path, {
    bool auth = true,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    return _send('GET', path, auth: auth, timeout: timeout);
  }

  static Future<http.Response> post(
    String path, {
    Map<String, dynamic>? body,
    bool auth = true,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    return _send('POST', path, body: body, auth: auth, timeout: timeout);
  }

  static Future<http.Response> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    required bool auth,
    required Duration timeout,
    bool retried = false,
  }) async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (auth) {
      final token = currentAccessToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    final uri = Uri.parse('${AppConfig.djangoApiUrl}$path');
    final res = method == 'GET'
        ? await http.get(uri, headers: headers).timeout(timeout)
        : await http
              .post(uri, headers: headers, body: jsonEncode(body ?? {}))
              .timeout(timeout);

    if (auth && res.statusCode == 401 && !retried) {
      final refreshed = await _refreshSupabaseSession();
      if (refreshed) {
        return _send(
          method,
          path,
          body: body,
          auth: auth,
          timeout: timeout,
          retried: true,
        );
      }
    }
    return res;
  }
}
