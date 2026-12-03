import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class RealtimeTrackingService {
  RealtimeChannel? _channel;

  void subscribeToRide(
    int rideId, {
    required void Function(LatLng driverLocation) onDriverLocation,
  }) {
    unsubscribe();
    try {
      final client = Supabase.instance.client;
      _channel = client
          .channel('ride_tracking_$rideId')
          .onBroadcast(
            event: 'driver_location',
            callback: (payload) {
              final lat = payload['lat'];
              final lng = payload['lng'];
              if (lat is num && lng is num) {
                onDriverLocation(LatLng(lat.toDouble(), lng.toDouble()));
              }
            },
          )
          .subscribe();
    } catch (e) {
      debugPrint('Supabase Realtime no disponible (usando polling): $e');
    }
  }

  Future<void> unsubscribe() async {
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      try {
        await Supabase.instance.client.removeChannel(ch);
      } catch (_) {}
    }
  }
}
