import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api_client.dart';
import '../../core/brand_theme.dart';
import '../dashboard/driver_dashboard_screen.dart';
import 'driver_register_screen.dart';

/// Pantalla de autenticación de conductores con Supabase Auth:
/// - Correo + Contraseña (Iniciar Sesión / Crear Cuenta / Recuperar Clave)
/// - Continuar con Google (OAuth)
class DriverPhoneAuthScreen extends StatefulWidget {
  const DriverPhoneAuthScreen({super.key});

  @override
  State<DriverPhoneAuthScreen> createState() => _DriverPhoneAuthScreenState();
}

class _DriverPhoneAuthScreenState extends State<DriverPhoneAuthScreen> {
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _isSignUp = false;
  bool _loading = false;
  bool _obscurePassword = true;
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    try {
      _authSub = Supabase.instance.client.auth.onAuthStateChange.listen((data) {
        if (data.event == AuthChangeEvent.signedIn && mounted) {
          _continueAfterSupabaseAuth();
        }
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submitEmailAuth() async {
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (email.isEmpty || !email.contains('@')) {
      _showMsg('Ingresa un correo electrónico válido.');
      return;
    }
    if (password.length < 6) {
      _showMsg('La contraseña debe tener al menos 6 caracteres.');
      return;
    }

    setState(() => _loading = true);
    try {
      final auth = Supabase.instance.client.auth;
      if (_isSignUp) {
        final res = await auth.signUp(email: email, password: password);
        if (!mounted) return;
        if (res.session == null) {
          _showMsg(
            'Cuenta creada. Revisa tu correo para confirmarla y luego inicia sesión.',
            isError: false,
          );
          setState(() => _isSignUp = false);
          return;
        }
      } else {
        await auth.signInWithPassword(email: email, password: password);
      }
      if (!mounted) return;
      await _continueAfterSupabaseAuth();
    } on AuthException catch (e) {
      if (mounted) _showMsg(e.message);
    } catch (e) {
      if (mounted) _showMsg('Error de autenticación: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _signInWithGoogle() async {
    setState(() => _loading = true);
    try {
      await Supabase.instance.client.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: kIsWeb ? null : DriverConfig.oauthRedirectUrl,
      );
    } on AuthException catch (e) {
      if (mounted) _showMsg(e.message);
    } catch (_) {
      if (mounted) {
        _showMsg('No se pudo iniciar con Google. Verifica el proveedor en Supabase.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resetPassword() async {
    final email = _emailCtrl.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      _showMsg('Escribe tu correo arriba para enviarte el enlace de recuperación.');
      return;
    }
    try {
      await Supabase.instance.client.auth.resetPasswordForEmail(email);
      if (mounted) {
        _showMsg(
          'Te enviamos un enlace a $email para restablecer tu contraseña.',
          isError: false,
        );
      }
    } on AuthException catch (e) {
      if (mounted) _showMsg(e.message);
    }
  }

  Future<void> _continueAfterSupabaseAuth() async {
    try {
      final res = await DriverApiClient.get('/auth/me');
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        final profileCompleted = data['profile_completed'] == true;
        final hasDriverProfile = data['driver_profile'] != null;

        if (profileCompleted && hasDriverProfile) {
          final userId = data['user_id'] as int;
          final phone = data['phone'].toString();
          final fullName = data['full_name'].toString();
          await DriverApiClient.saveProfileCache(
            userId: userId,
            phone: phone,
            fullName: fullName,
            hasDriverProfile: true,
          );
          if (!mounted) return;
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (_) => DriverDashboardScreen(
                userId: userId,
                phone: phone,
                fullName: fullName,
              ),
            ),
          );
          return;
        }

        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => DriverRegisterScreen(
              initialName: data['full_name']?.toString() ?? '',
              initialPhone: data['phone']?.toString() ?? '',
              profileAlreadySynced: profileCompleted,
            ),
          ),
        );
      } else {
        _showMsg('No se pudo validar tu perfil en el servidor (HTTP ${res.statusCode}).');
      }
    } catch (e) {
      if (mounted) _showMsg('Error conectando con Django API: $e');
    }
  }

  void _showMsg(String msg, {bool isError = true}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: isError ? Colors.red.shade700 : Colors.green.shade700,
        content: Text(msg),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('BananaGo Conductor')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: BrandColors.pureWhite,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: BrandColors.bananaYellow,
                        width: 2.5,
                      ),
                    ),
                    child: Image.asset(
                      BrandColors.logoAsset,
                      height: 140,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: BrandColors.matteBlack,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Text(
                      'PORTAL CONDUCTORES',
                      style: TextStyle(
                        color: BrandColors.bananaYellow,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  BrandColors.slogan,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: BrandColors.leafGreen,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _isSignUp
                      ? 'Crea tu cuenta y luego registra tu vehículo y documentos.'
                      : 'Inicia sesión para recibir viajes o revisar tu aprobación.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.black54),
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(
                    labelText: 'Correo electrónico',
                    prefixIcon: const Icon(Icons.email_outlined),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _passwordCtrl,
                  obscureText: _obscurePassword,
                  decoration: InputDecoration(
                    labelText: 'Contraseña',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_off
                            : Icons.visibility,
                      ),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                if (!_isSignUp)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _loading ? null : _resetPassword,
                      child: const Text('¿Olvidaste tu contraseña?'),
                    ),
                  ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _loading ? null : _submitEmailAuth,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  child: _loading
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : Text(
                          _isSignUp ? 'Crear Cuenta' : 'Iniciar Sesión',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _loading ? null : _signInWithGoogle,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: const Icon(Icons.g_mobiledata, size: 28),
                  label: const Text('Continuar con Google'),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _loading
                      ? null
                      : () => setState(() => _isSignUp = !_isSignUp),
                  child: Text(
                    _isSignUp
                        ? '¿Ya tienes cuenta? Inicia sesión'
                        : '¿Nuevo conductor? Crea tu cuenta aquí',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
