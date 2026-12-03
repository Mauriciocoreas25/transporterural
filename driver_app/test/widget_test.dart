import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:driver_app/core/api_client.dart';
import 'package:driver_app/main.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DriverApiClient.enableTestSession(accessToken: null);
  });

  tearDown(() {
    DriverApiClient.disableTestSession();
  });

  test('normalizeSvPhone handles prefix cleanly', () {
    expect(normalizeSvPhone('7554-1122'), '+503 7554-1122');
    expect(normalizeSvPhone('+503 7554-1122'), '+503 7554-1122');
  });

  test('DriverApiClient caches and clears profile metadata', () async {
    await DriverApiClient.saveProfileCache(
      userId: 9,
      phone: '+503 7554-1122',
      fullName: 'Carlos Conductor',
      hasDriverProfile: false,
    );

    var session = await DriverApiClient.loadProfileCache();
    expect(session, isNotNull);
    expect(session!['has_driver_profile'], isFalse);

    await DriverApiClient.markProfileRegistered();
    session = await DriverApiClient.loadProfileCache();
    expect(session!['has_driver_profile'], isTrue);

    await DriverApiClient.clearSession();
    expect(await DriverApiClient.loadProfileCache(), isNull);
  });

  testWidgets('DriverApp renders Supabase Auth login when signed out', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const DriverApp());
    await tester.pumpAndSettle();

    expect(find.text('BananaGo Conductor'), findsOneWidget);
    expect(find.text('Barato, rápido y sin vueltas'), findsOneWidget);
    expect(find.text('Iniciar Sesión'), findsOneWidget);
    expect(find.text('Continuar con Google'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
  });
}
