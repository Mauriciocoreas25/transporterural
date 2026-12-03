import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'api_client.dart';

/// Transmite la ubicación GPS del conductor mientras está en línea o en viaje:
/// 1) Broadcast en tiempo real por Supabase Realtime (`ride_tracking_<rideId>`)
/// 2) Sincronización ligera con Django (`POST /driver/status`) cada >= 10s
class DriverLocationService {
  StreamSubscription<Position>? _positionSub;
  RealtimeChannel? _broadcastChannel;
  int? _activeRideId;
  DateTime _lastBackendSync = DateTime.fromMillisecondsSinceEpoch(0);

  bool get isRunning => _positionSub != null;

  Future<bool> start({
    int? activeRideId,
    required void Function(LatLng location) onLocationUpdate,
  }) async {
    _activeRideId = activeRideId;
    _attachRideChannel(activeRideId);

    if (_positionSub != null) return true;

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return false;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return false;
      }

      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 15,
        ),
      ).listen(
        (pos) => _handlePosition(pos, onLocationUpdate),
        onError: (e) => debugPrint('Error GPS conductor: $e'),
      );
      return true;
    } catch (e) {
      debugPrint('No se pudo iniciar GPS conductor: $e');
      return false;
    }
  }

  void setActiveRide(int? rideId) {
    if (_activeRideId == rideId) return;
    _activeRideId = rideId;
    _attachRideChannel(rideId);
  }

  void _attachRideChannel(int? rideId) {
    final prev = _broadcastChannel;
    _broadcastChannel = null;
    if (prev != null) {
      try {
        Supabase.instance.client.removeChannel(prev);
      } catch (_) {}
    }

    if (rideId == null) return;
    try {
      _broadcastChannel = Supabase.instance.client
          .channel('ride_tracking_$rideId')
          .subscribe();
    } catch (e) {
      debugPrint('Supabase Realtime broadcast no disponible: $e');
    }
  }

  Future<void> _handlePosition(
    Position pos,
    void Function(LatLng location) onLocationUpdate,
  ) async {
    final point = LatLng(pos.latitude, pos.longitude);
    onLocationUpdate(point);

    // 1. Broadcast en vivo para el mapa del pasajero
    final ch = _broadcastChannel;
    if (ch != null && _activeRideId != null) {
      try {
        await ch.sendBroadcastMessage(
          event: 'driver_location',
          payload: {
            'lat': pos.latitude,
            'lng': pos.longitude,
            'ts': DateTime.now().toIso8601String(),
          },
        );
      } catch (_) {}
    }

    // 2. Sincronización de respaldo con Django (máximo cada 10s para ahorrar datos rurales)
    final now = DateTime.now();
    if (now.difference(_lastBackendSync).inSeconds >= 10) {
      _lastBackendSync = now;
      try {
        await DriverApiClient.post(
          '/driver/status',
          body: {
            'is_online': true,
            'current_lat': pos.latitude,
            'current_lng': pos.longitude,
          },
          timeout: const Duration(seconds: 5),
        );
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    await _positionSub?.cancel();
    _positionSub = null;
    _activeRideId = null;
    final ch = _broadcastChannel;
    _broadcastChannel = null;
    if (ch != null) {
      try {
        await Supabase.instance.client.removeChannel(ch);
      } catch (_) {}
    }
  }
}
