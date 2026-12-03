import 'package:url_launcher/url_launcher.dart';

class ContactLauncher {
  static String _digitsOnly(String phone) {
    return phone.replaceAll(RegExp(r'[^0-9]'), '');
  }

  static Future<bool> callPhone(String phone) async {
    final cleaned = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (cleaned.isEmpty) return false;
    final uri = Uri(scheme: 'tel', path: cleaned);
    return launchUrl(uri, mode: LaunchMode.externalApplication);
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
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  static Future<bool> openGoogleMapsNavigation(double lat, double lng) async {
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving',
    );
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
