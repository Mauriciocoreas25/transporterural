import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class DriverConfig {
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
      'io.redtransporte.driver://login-callback/';
}

String normalizeSvPhone(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith('+')) return trimmed;
  return '+503 $trimmed';
}

class DriverApiClient {
  static const _kUserId = 'driver_user_id';
  static const _kPhone = 'driver_phone';
  static const _kName = 'driver_name';
  static const _kHasProfile = 'driver_has_profile';

  static String? _testAccessToken;
  static String? _testSupabaseUid;
  static bool _testMode = false;

  @visibleForTesting
  static void enableTestSession({String? accessToken, String? supabaseUid}) {
    _testMode = true;
    _testAccessToken = accessToken;
    _testSupabaseUid = supabaseUid;
  }

  @visibleForTesting
  static void disableTestSession() {
    _testMode = false;
    _testAccessToken = null;
    _testSupabaseUid = null;
  }

  static String? currentAccessToken() {
    if (_testMode) return _testAccessToken;
    try {
      return Supabase.instance.client.auth.currentSession?.accessToken;
    } catch (_) {
      return null;
    }
  }

  static String? currentSupabaseUid() {
    if (_testMode) return _testSupabaseUid;
    try {
      return Supabase.instance.client.auth.currentUser?.id;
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
    required bool hasDriverProfile,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kUserId, userId);
    await prefs.setString(_kPhone, phone);
    await prefs.setString(_kName, fullName);
    await prefs.setBool(_kHasProfile, hasDriverProfile);
  }

  static Future<void> markProfileRegistered() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kHasProfile, true);
  }

  static Future<Map<String, dynamic>?> loadProfileCache() async {
    final prefs = await SharedPreferences.getInstance();
    final userId = prefs.getInt(_kUserId);
    final phone = prefs.getString(_kPhone);
    final name = prefs.getString(_kName);
    if (userId == null || phone == null || name == null) return null;
    return {
      'user_id': userId,
      'phone': phone,
      'full_name': name,
      'has_driver_profile': prefs.getBool(_kHasProfile) ?? false,
    };
  }

  static Future<void> clearSession() async {
    if (!_testMode) {
      try {
        await Supabase.instance.client.auth.signOut();
      } catch (_) {}
    } else {
      _testAccessToken = null;
      _testSupabaseUid = null;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kUserId);
    await prefs.remove(_kPhone);
    await prefs.remove(_kName);
    await prefs.remove(_kHasProfile);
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

    final uri = Uri.parse('${DriverConfig.djangoApiUrl}$path');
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
