import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/api_client.dart';
import 'core/brand_theme.dart';
import 'features/auth/phone_login_screen.dart';
import 'features/booking/home_ride_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (AppConfig.supabasePublishableKey.isNotEmpty) {
    await Supabase.initialize(
      url: AppConfig.supabaseUrl,
      publishableKey: AppConfig.supabasePublishableKey,
    );
  }
  runApp(const PassengerApp());
}

class PassengerApp extends StatelessWidget {
  const PassengerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: BrandColors.brandName,
      debugShowCheckedModeBanner: false,
      theme: BrandTheme.build(),
      home: const SplashRouter(),
    );
  }
}

class SplashRouter extends StatefulWidget {
  const SplashRouter({super.key});

  @override
  State<SplashRouter> createState() => _SplashRouterState();
}

class _SplashRouterState extends State<SplashRouter> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkSession());
  }

  Future<void> _checkSession() async {
    if (!PassengerApiClient.hasSupabaseSession()) {
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const PhoneLoginScreen()),
      );
      return;
    }

    // Si hay sesión Supabase activa, consultamos perfil en Django (con respaldo offline)
    try {
      final res = await PassengerApiClient.get('/auth/me');
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        if (data['profile_completed'] == true) {
          final phone = data['phone'].toString();
          final name = data['full_name'].toString();
          await PassengerApiClient.saveProfileCache(
            userId: data['user_id'] as int,
            phone: phone,
            fullName: name,
          );
          if (!mounted) return;
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (_) => HomeRideScreen(phone: phone, fullName: name),
            ),
          );
          return;
        }
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => CompleteProfileScreen(
              initialName: data['full_name']?.toString() ?? '',
            ),
          ),
        );
        return;
      }
    } catch (_) {
      // Sin señal: permitimos entrar con perfil cacheado para modo offline
      final cached = await PassengerApiClient.loadProfileCache();
      if (!mounted) return;
      if (cached != null) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => HomeRideScreen(
              phone: cached['phone'].toString(),
              fullName: cached['full_name'].toString(),
            ),
          ),
        );
        return;
      }
    }

    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => const PhoneLoginScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BrandColors.pureWhite,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: Image.asset(
                BrandColors.logoAsset,
                width: 170,
                height: 170,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              BrandColors.slogan,
              style: TextStyle(
                color: BrandColors.leafGreen,
                fontWeight: FontWeight.w700,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 20),
            const CircularProgressIndicator(color: BrandColors.matteBlack),
          ],
        ),
      ),
    );
  }
}
