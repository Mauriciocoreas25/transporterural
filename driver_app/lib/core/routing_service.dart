import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class RouteResult {
  final List<LatLng> points;
  final double distanceKm;
  final int durationMinutes;
  final String? nextInstruction;
  final bool isFallback;

  const RouteResult({
    required this.points,
    required this.distanceKm,
    required this.durationMinutes,
    this.nextInstruction,
    this.isFallback = false,
  });
}

class RoutingService {
  static const _distance = Distance();

  /// Obtiene la ruta real por carretera usando OSRM (OpenStreetMap Routing Machine).
  /// Si no hay internet o el servidor no responde, devuelve una línea directa con
  /// distancia y tiempo estimados para que el conductor nunca quede sin guía.
  static Future<RouteResult> fetchDrivingRoute(LatLng from, LatLng to) async {
    try {
      final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${from.longitude},${from.latitude};${to.longitude},${to.latitude}'
        '?overview=full&geometries=geojson&steps=true',
      );
      final res = await http
          .get(
            url,
            headers: const {'User-Agent': 'BananaGoDriver/2.0 (El Salvador)'},
          )
          .timeout(const Duration(seconds: 7));

      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        final routes = data['routes'] as List<dynamic>?;
        if (routes != null && routes.isNotEmpty) {
          final route = routes.first as Map<String, dynamic>;
          final geometry = route['geometry'] as Map<String, dynamic>?;
          final coords = geometry?['coordinates'] as List<dynamic>?;

          final points = <LatLng>[];
          if (coords != null) {
            for (final c in coords) {
              if (c is List && c.length >= 2) {
                points.add(
                  LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()),
                );
              }
            }
          }

          final distMeters = (route['distance'] as num?)?.toDouble() ?? 0.0;
          final durSeconds = (route['duration'] as num?)?.toDouble() ?? 0.0;
          final nextInstruction = _extractNextInstruction(route);

          if (points.length >= 2) {
            return RouteResult(
              points: points,
              distanceKm: distMeters / 1000.0,
              durationMinutes: (durSeconds / 60.0).ceil().clamp(1, 999),
              nextInstruction: nextInstruction,
              isFallback: false,
            );
          }
        }
      }
    } catch (_) {
      // Fallback directo abajo
    }

    final meters = _distance.as(LengthUnit.Meter, from, to);
    final km = meters / 1000.0;
    // Velocidad promedio rural conservadora ~32 km/h
    final minutes = ((km / 32.0) * 60.0).ceil().clamp(1, 999);
    return RouteResult(
      points: [from, to],
      distanceKm: km,
      durationMinutes: minutes,
      nextInstruction: 'Ruta directa (sin conexión al servidor de rutas)',
      isFallback: true,
    );
  }

  static String? _extractNextInstruction(Map<String, dynamic> route) {
    final legs = route['legs'] as List<dynamic>?;
    if (legs == null || legs.isEmpty) return null;
    final steps = (legs.first as Map<String, dynamic>)['steps'] as List<dynamic>?;
    if (steps == null || steps.isEmpty) return null;

    // Elegir el primer paso relevante (si hay más de uno, mostrar el giro próximo)
    Map<String, dynamic> step = steps.first as Map<String, dynamic>;
    if (steps.length > 1) {
      final firstDist = (step['distance'] as num?)?.toDouble() ?? 0.0;
      if (firstDist < 40) {
        step = steps[1] as Map<String, dynamic>;
      }
    }

    final maneuver = step['maneuver'] as Map<String, dynamic>?;
    if (maneuver == null) return null;
    final type = maneuver['type']?.toString() ?? '';
    final modifier = maneuver['modifier']?.toString() ?? '';
    final street = (step['name']?.toString() ?? '').trim();
    final stepDist = (step['distance'] as num?)?.toDouble() ?? 0.0;

    final action = _translateManeuver(type, modifier);
    final distLabel = stepDist >= 1000
        ? '${(stepDist / 1000).toStringAsFixed(1)} km'
        : '${stepDist.round()} m';

    if (type == 'arrive') {
      return 'Llegarás a tu destino en $distLabel';
    }
    if (street.isNotEmpty) {
      return '$action por $street ($distLabel)';
    }
    return '$action ($distLabel)';
  }

  static String _translateManeuver(String type, String modifier) {
    if (type == 'arrive') return 'Llegada al destino';
    if (type == 'roundabout' || type == 'rotary') return 'Entra a la rotonda';
    if (type == 'depart') return 'Sal hacia adelante';

    switch (modifier) {
      case 'left':
        return 'Gira a la izquierda';
      case 'slight left':
        return 'Mantente a la izquierda';
      case 'sharp left':
        return 'Giro cerrado a la izquierda';
      case 'right':
        return 'Gira a la derecha';
      case 'slight right':
        return 'Mantente a la derecha';
      case 'sharp right':
        return 'Giro cerrado a la derecha';
      case 'uturn':
        return 'Da vuelta en U';
      case 'straight':
      default:
        return 'Continúa recto';
    }
  }
}
