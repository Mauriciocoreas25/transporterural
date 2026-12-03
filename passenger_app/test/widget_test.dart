import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:passenger_app/core/api_client.dart';
import 'package:passenger_app/data/models.dart';
import 'package:passenger_app/data/offline_store.dart';
import 'package:passenger_app/features/booking/landmark_picker_sheet.dart';
import 'package:passenger_app/main.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PassengerApiClient.enableTestSession(accessToken: null);
  });

  tearDown(() {
    PassengerApiClient.disableTestSession();
  });

  test('normalizeSvPhone adds +503 prefix only when missing', () {
    expect(normalizeSvPhone('7845-9921'), '+503 7845-9921');
    expect(normalizeSvPhone('+503 7845-9921'), '+503 7845-9921');
    expect(normalizeSvPhone('  7000-1111  '), '+503 7000-1111');
  });

  test('PassengerApiClient caches and clears profile metadata', () async {
    await PassengerApiClient.saveProfileCache(
      userId: 7,
      phone: '+503 7845-9921',
      fullName: 'Ana Rural',
    );

    final loaded = await PassengerApiClient.loadProfileCache();
    expect(loaded, isNotNull);
    expect(loaded!['user_id'], 7);
    expect(loaded['phone'], '+503 7845-9921');

    await PassengerApiClient.clearSession();
    expect(await PassengerApiClient.loadProfileCache(), isNull);
  });

  test('OfflineStore persists catalog and offline ride queue', () async {
    final sampleCatalog = {
      'municipality': {'id': 1, 'name': 'San Miguel'},
      'rates': [
        {
          'vehicle_type': 'auto',
          'base_fare': 2.5,
          'price_per_km': 0.8,
          'rural_surcharge': 0.5,
        },
      ],
      'cantons': [
        {
          'id': 10,
          'name': 'Hato Nuevo',
          'communities': [
            {
              'id': 100,
              'name': 'El Centro',
              'landmarks': [
                {
                  'id': 1000,
                  'name': 'Iglesia Central',
                  'category': 'iglesia',
                  'lat': 13.5042,
                  'lng': -88.1585,
                },
              ],
            },
          ],
        },
      ],
    };

    await OfflineStore.saveCatalogRaw(jsonEncode(sampleCatalog));
    final parsed = await OfflineStore.loadCatalog();
    expect(parsed, isNotNull);
    expect(parsed!.municipalityName, 'San Miguel');
    expect(parsed.cantons, ['Hato Nuevo']);
    expect(parsed.landmarks.single.name, 'Iglesia Central');

    final count = await OfflineStore.enqueueRide({
      'client_request_id': 'req-1',
      'municipality_id': 1,
    });
    expect(count, 1);
    expect((await OfflineStore.loadQueue()).first['client_request_id'], 'req-1');

    await OfflineStore.clearQueue();
    expect(await OfflineStore.pendingQueueCount(), 0);
  });

  testWidgets('PassengerApp renders Supabase Auth login when signed out', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const PassengerApp());
    await tester.pumpAndSettle();

    expect(find.text('Barato, rápido y sin vueltas'), findsOneWidget);
    expect(find.text('Iniciar Sesión'), findsOneWidget);
    expect(find.text('Continuar con Google'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
  });

  testWidgets('LandmarkPickerSheet filters by canton chip', (
    WidgetTester tester,
  ) async {
    const landmarks = [
      RuralLandmark(
        id: 1,
        name: 'Iglesia San José',
        category: 'iglesia',
        communityName: 'Caserío Norte',
        cantonName: 'Hato Nuevo',
        lat: 13.50,
        lng: -88.15,
      ),
      RuralLandmark(
        id: 2,
        name: 'Escuela El Roble',
        category: 'escuela',
        communityName: 'Caserío Sur',
        cantonName: 'El Volcán',
        lat: 13.48,
        lng: -88.20,
      ),
    ];

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: LandmarkPickerSheet(
            title: 'Punto de Partida',
            landmarks: landmarks,
            cantons: ['Hato Nuevo', 'El Volcán'],
          ),
        ),
      ),
    );

    expect(find.text('Iglesia San José'), findsOneWidget);
    expect(find.text('Escuela El Roble'), findsOneWidget);

    await tester.tap(find.text('El Volcán'));
    await tester.pump();
    expect(find.text('Iglesia San José'), findsNothing);
    expect(find.text('Escuela El Roble'), findsOneWidget);
  });
}
