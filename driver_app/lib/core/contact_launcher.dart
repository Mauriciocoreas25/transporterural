import 'package:url_launcher/url_launcher.dart';

class ContactLauncher {
  static String _digitsOnly(String phone) {
    return phone.replaceAll(RegExp(r'[^0-9]'), '');
  }

  static Future<bool> callPhone(String phone) async {
    final cleaned = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (cleaned.isEmpty) return false;
    final uri = Uri(scheme: 'tel', path: cleaned);
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openWhatsApp(String phone, {String message = ''}) async {
    final digits = _digitsOnly(phone);
    if (digits.isEmpty) return false;
    final encoded = Uri.encodeComponent(message);
    final uri = Uri.parse(
      message.isEmpty
          ? 'https://wa.me/$digits'
          : 'https://wa.me/$digits?text=$encoded',
    );
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Abre Waze directamente en modo navegación (app nativa o enlace universal).
  static Future<bool> openWazeNavigation(double lat, double lng) async {
    final nativeUri = Uri.parse('waze://?ll=$lat,$lng&navigate=yes');
    try {
      if (await canLaunchUrl(nativeUri)) {
        final launched = await launchUrl(
          nativeUri,
          mode: LaunchMode.externalApplication,
        );
        if (launched) return true;
      }
    } catch (_) {}

    final webUri = Uri.parse('https://waze.com/ul?ll=$lat,$lng&navigate=yes');
    try {
      return await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Abre el selector nativo de mapas de Android (`geo:`), compatible con
  /// OsmAnd, Organic Maps (offline), MAPS.ME, Waze, Petal Maps y Google Maps.
  static Future<bool> openNativeGeoMap(
    double lat,
    double lng, {
    String label = 'Destino BananaGo',
  }) async {
    final encodedLabel = Uri.encodeComponent(label);
    final geoUri = Uri.parse('geo:$lat,$lng?q=$lat,$lng($encodedLabel)');
    try {
      final launched = await launchUrl(
        geoUri,
        mode: LaunchMode.externalApplication,
      );
      if (launched) return true;
    } catch (_) {}

    final osmUri = Uri.parse(
      'https://www.openstreetmap.org/directions?engine=fossgis_osrm_car&route=;$lat,$lng',
    );
    try {
      return await launchUrl(osmUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Alternativa opcional: abre Google Maps intentando primero el intent directo
  /// de navegación y cayendo a la URL web si no está disponible.
  static Future<bool> openGoogleMapsNavigation(double lat, double lng) async {
    final navUri = Uri.parse('google.navigation:q=$lat,$lng&mode=d');
    try {
      if (await canLaunchUrl(navUri)) {
        final launched = await launchUrl(
          navUri,
          mode: LaunchMode.externalApplication,
        );
        if (launched) return true;
      }
    } catch (_) {}

    final webUri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving',
    );
    try {
      return await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
