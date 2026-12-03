import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/api_client.dart';
import 'core/brand_theme.dart';
import 'features/auth/driver_phone_auth_screen.dart';
import 'features/auth/driver_register_screen.dart';
import 'features/dashboard/driver_dashboard_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (DriverConfig.supabasePublishableKey.isNotEmpty) {
    await Supabase.initialize(
      url: DriverConfig.supabaseUrl,
      publishableKey: DriverConfig.supabasePublishableKey,
    );
  }
  runApp(const DriverApp());
}

class DriverApp extends StatelessWidget {
  const DriverApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: BrandColors.brandName,
      debugShowCheckedModeBanner: false,
      theme: BrandTheme.build(),
      home: const DriverSplashRouter(),
    );
  }
}

class DriverSplashRouter extends StatefulWidget {
  const DriverSplashRouter({super.key});

  @override
  State<DriverSplashRouter> createState() => _DriverSplashRouterState();
}

class _DriverSplashRouterState extends State<DriverSplashRouter> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkDriverSession());
  }

  Future<void> _checkDriverSession() async {
    if (!DriverApiClient.hasSupabaseSession()) {
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const DriverPhoneAuthScreen()),
      );
      return;
    }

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
        return;
      }
    } catch (_) {
      final cached = await DriverApiClient.loadProfileCache();
      if (!mounted) return;
      if (cached != null && cached['has_driver_profile'] == true) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => DriverDashboardScreen(
              userId: cached['user_id'] as int,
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
      MaterialPageRoute(builder: (_) => const DriverPhoneAuthScreen()),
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
