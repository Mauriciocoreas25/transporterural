import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api_client.dart';
import '../dashboard/driver_dashboard_screen.dart';
import 'driver_phone_auth_screen.dart';

class DriverRegisterScreen extends StatefulWidget {
  final String initialName;
  final String initialPhone;
  final bool profileAlreadySynced;

  const DriverRegisterScreen({
    super.key,
    this.initialName = '',
    this.initialPhone = '',
    this.profileAlreadySynced = false,
  });

  @override
  State<DriverRegisterScreen> createState() => _DriverRegisterScreenState();
}

class _DriverRegisterScreenState extends State<DriverRegisterScreen> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _phoneCtrl;
  final _modelCtrl = TextEditingController();
  final _plateCtrl = TextEditingController();

  String _vehicleType = 'auto';
  int _municipalityId = 1;
  var _municipalities = <dynamic>[];

  XFile? _licenseFile;
  XFile? _circulationFile;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName);
    _phoneCtrl = TextEditingController(text: widget.initialPhone);
    _fetchMunicipalities();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _modelCtrl.dispose();
    _plateCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchMunicipalities() async {
    try {
      final res = await DriverApiClient.get(
        '/geography/municipalities',
        auth: false,
      );
      if (res.statusCode == 200 && mounted) {
        final list = jsonDecode(utf8.decode(res.bodyBytes)) as List<dynamic>;
        setState(() {
          _municipalities = list;
          if (_municipalities.isNotEmpty) {
            _municipalityId = _municipalities.first['id'] as int;
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _pickDocument(bool isLicense) async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 75,
    );
    if (picked != null && mounted) {
      setState(() {
        if (isLicense) {
          _licenseFile = picked;
        } else {
          _circulationFile = picked;
        }
      });
    }
  }

  /// Sube el documento dentro de la carpeta privada `<auth.uid()>/...`
  /// cumpliendo exactamente la política RLS de Supabase Storage.
  Future<String> _uploadToSupabaseStorage(XFile? file, String prefix) async {
    final uid = DriverApiClient.currentSupabaseUid() ?? 'sin_uid';
    final objectPath =
        '$uid/${prefix}_${DateTime.now().millisecondsSinceEpoch}.jpg';
    if (file == null || DriverConfig.supabasePublishableKey.isEmpty) {
      return 'driver_docs/$objectPath';
    }
    final Uint8List bytes = await file.readAsBytes();
    final storage = Supabase.instance.client.storage.from('driver_docs');
    await storage.uploadBinary(
      objectPath,
      bytes,
      fileOptions: const FileOptions(contentType: 'image/jpeg'),
    );
    return 'driver_docs/$objectPath';
  }

  String _extractError(String body, String fallback) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {}
    return fallback;
  }

  Future<void> _submitRegistration() async {
    final fullName = _nameCtrl.text.trim();
    final rawPhone = _phoneCtrl.text.trim();
    if (fullName.isEmpty ||
        rawPhone.isEmpty ||
        _modelCtrl.text.trim().isEmpty ||
        _plateCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Completa todos los datos del conductor y vehículo.'),
        ),
      );
      return;
    }

    setState(() => _submitting = true);
    final phone = normalizeSvPhone(rawPhone);

    try {
      // 1. Sincronizar perfil base (Nombre + Teléfono +503) con el UID de Supabase
      final syncRes = await DriverApiClient.post(
        '/auth/sync-profile',
        body: {
          'full_name': fullName,
          'phone': phone,
          'role': 'driver',
        },
      );
      if (syncRes.statusCode != 200) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: Colors.red.shade700,
              content: Text(
                _extractError(
                  utf8.decode(syncRes.bodyBytes),
                  'Error guardando perfil (HTTP ${syncRes.statusCode})',
                ),
              ),
            ),
          );
        }
        return;
      }

      // 2. Subir documentos a carpeta privada <auth.uid()>/ en driver_docs
      final licensePath = await _uploadToSupabaseStorage(
        _licenseFile,
        'licencia',
      );
      final cardPath = await _uploadToSupabaseStorage(
        _circulationFile,
        'tarjeta',
      );

      // 3. Registrar unidad en Django
      final res = await DriverApiClient.post(
        '/driver/register',
        timeout: const Duration(seconds: 8),
        body: {
          'full_name': fullName,
          'municipality_id': _municipalityId,
          'vehicle_type': _vehicleType,
          'brand_model': _modelCtrl.text.trim(),
          'plate_number': _plateCtrl.text.trim().toUpperCase(),
          'license_doc_url': licensePath,
          'circulation_card_url': cardPath,
        },
      );

      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        final userId = data['user_id'] as int;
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
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red.shade700,
            content: Text(
              _extractError(
                utf8.decode(res.bodyBytes),
                'Error al registrar unidad (HTTP ${res.statusCode})',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error al registrar: $e')));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Registro de Unidad'),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Cerrar sesión',
            onPressed: () async {
              await DriverApiClient.clearSession();
              if (!context.mounted) return;
              Navigator.pushAndRemoveUntil(
                context,
                MaterialPageRoute(
                  builder: (_) => const DriverPhoneAuthScreen(),
                ),
                (_) => false,
              );
            },
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Completa tu Perfil de Conductor',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Ingresa tu teléfono (+503), datos del vehículo y fotos para aprobación.',
                  style: TextStyle(color: Colors.black54),
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: _nameCtrl,
                  decoration: InputDecoration(
                    labelText: 'Nombre completo',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(
                    labelText: 'Teléfono (+503)',
                    hintText: '7554-1122',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (_municipalities.isNotEmpty)
                  DropdownButtonFormField<int>(
                    key: ValueKey('muni_$_municipalityId'),
                    initialValue: _municipalityId,
                    decoration: InputDecoration(
                      labelText: 'Municipio de Operación',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    items: _municipalities
                        .map(
                          (m) => DropdownMenuItem<int>(
                            value: m['id'] as int,
                            child: Text('${m['name']} (${m['department']})'),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => _municipalityId = v ?? 1),
                  ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey('veh_$_vehicleType'),
                  initialValue: _vehicleType,
                  decoration: InputDecoration(
                    labelText: 'Tipo de Vehículo',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'moto', child: Text('Moto')),
                    DropdownMenuItem(value: 'auto', child: Text('Automóvil')),
                    DropdownMenuItem(
                      value: 'pickup',
                      child: Text('Pick-up (Rural / Carga)'),
                    ),
                  ],
                  onChanged: (v) => setState(() => _vehicleType = v ?? 'auto'),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _modelCtrl,
                        decoration: InputDecoration(
                          labelText: 'Marca / Modelo',
                          hintText: 'Toyota Hilux',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _plateCtrl,
                        decoration: InputDecoration(
                          labelText: 'Placa',
                          hintText: 'P-458-921',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () => _pickDocument(true),
                  icon: Icon(
                    _licenseFile != null
                        ? Icons.check_circle
                        : Icons.upload_file,
                    color: _licenseFile != null ? Colors.green : null,
                  ),
                  label: Text(
                    _licenseFile != null
                        ? 'Licencia seleccionada'
                        : 'Subir Foto de Licencia',
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => _pickDocument(false),
                  icon: Icon(
                    _circulationFile != null
                        ? Icons.check_circle
                        : Icons.upload_file,
                    color: _circulationFile != null ? Colors.green : null,
                  ),
                  label: Text(
                    _circulationFile != null
                        ? 'Tarjeta de Circulación seleccionada'
                        : 'Subir Tarjeta de Circulación',
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _submitting ? null : _submitRegistration,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  child: _submitting
                      ? const CircularProgressIndicator(color: Colors.white)
                      : const Text(
                          'Enviar Solicitud de Conductor',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
