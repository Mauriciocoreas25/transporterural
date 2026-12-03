import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class PlacePoint {
  final String address;
  final double lat;
  final double lng;

  const PlacePoint({
    required this.address,
    required this.lat,
    required this.lng,
  });

  LatLng get latLng => LatLng(lat, lng);
}

class GeocodingService {
  static const _headers = {
    'User-Agent': 'RedTransporteRuralApp/2.0 (ElSalvador)',
    'Accept-Language': 'es',
  };

  /// Convierte coordenadas GPS en una dirección legible (calle/colonia/cantón/municipio).
  /// Si no hay señal, devuelve las coordenadas como respaldo limpio.
  static Future<String> reverseGeocode(LatLng point) async {
    final fallback =
        'Ubicación GPS (${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)})';
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse'
        '?format=jsonv2&lat=${point.latitude}&lon=${point.longitude}&zoom=17&addressdetails=1',
      );
      final res = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return fallback;

      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final addr = data['address'] as Map<String, dynamic>?;
      if (addr != null) {
        final parts = <String>[];
        for (final key in [
          'amenity',
          'road',
          'neighbourhood',
          'suburb',
          'village',
          'hamlet',
          'town',
          'city',
          'municipality',
        ]) {
          final val = addr[key]?.toString().trim();
          if (val != null && val.isNotEmpty && !parts.contains(val)) {
            parts.add(val);
            if (parts.length >= 3) break;
          }
        }
        if (parts.isNotEmpty) return parts.join(', ');
      }

      final display = data['display_name']?.toString().trim();
      if (display != null && display.isNotEmpty) {
        final shortParts = display.split(',').take(3).map((e) => e.trim()).toList();
        return shortParts.join(', ');
      }
      return fallback;
    } catch (_) {
      return fallback;
    }
  }

  /// Busca cualquier calle, cantón, colonia, parque o comercio en El Salvador.
  static Future<List<PlacePoint>> searchPlaces(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 3) return [];
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/search'
        '?format=jsonv2&countrycodes=sv&limit=8&q=${Uri.encodeQueryComponent(trimmed)}',
      );
      final res = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return [];
      final list = jsonDecode(utf8.decode(res.bodyBytes)) as List<dynamic>;
      return list.map((item) {
        final m = item as Map<String, dynamic>;
        final display = m['display_name']?.toString() ?? trimmed;
        final shortName = display
            .split(',')
            .take(3)
            .map((e) => e.trim())
            .join(', ');
        return PlacePoint(
          address: shortName,
          lat: double.parse(m['lat'].toString()),
          lng: double.parse(m['lon'].toString()),
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }
}
