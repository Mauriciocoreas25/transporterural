import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api_client.dart';
import '../../core/brand_theme.dart';
import '../../core/contact_launcher.dart';
import '../../core/geocoding_service.dart';
import '../../core/realtime_tracking_service.dart';
import '../../data/models.dart';
import '../../data/offline_store.dart';
import '../auth/phone_login_screen.dart';
import 'place_search_sheet.dart';

class HomeRideScreen extends StatefulWidget {
  final String phone;
  final String fullName;
  const HomeRideScreen({
    super.key,
    required this.phone,
    required this.fullName,
  });

  @override
  State<HomeRideScreen> createState() => _HomeRideScreenState();
}

class _HomeRideScreenState extends State<HomeRideScreen> {
  final MapController _mapController = MapController();
  final RealtimeTrackingService _realtimeTracking = RealtimeTrackingService();

  bool _isOnline = true;
  int _pendingOfflineCount = 0;

  // Municipio y tarifas (se descargan automáticamente, sin requerir landmarks manuales)
  int _municipalityId = 1;
  String _municipalityName = 'San Miguel';
  List<MunicipalRateModel> _rates = [];

  // Ubicaciones seleccionadas libremente por GPS / Mapa / Buscador
  PlacePoint? _originPlace;
  PlacePoint? _destPlace;
  bool _pickingOriginOnMap = true; // true = toque fija Origen, false = Destino
  bool _locatingGps = false;
  bool _resolvingAddress = false;

  String _selectedVehicle = 'auto';
  String _paymentMethod = 'cash';
  DateTime? _scheduledFor;
  final _noteCtrl = TextEditingController();

  // Viaje activo
  int? _activeRideId;
  String _activeRideStatus = '';
  double _activeRideFare = 0.0;
  String? _activeDriverName;
  String? _activeDriverPhone;
  String? _activeVehicleInfo;
  LatLng? _driverLatLng;
  Timer? _pollingTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    _initScreen();
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final nowOnline = !results.contains(ConnectivityResult.none);
      if (!mounted) return;
      setState(() => _isOnline = nowOnline);
      if (nowOnline) {
        _syncOfflineQueue();
        _syncRatesFromDjango();
      }
    });
  }

  @override
  void dispose() {
    _pollingTimer?.cancel();
    _realtimeTracking.unsubscribe();
    _connectivitySub?.cancel();
    _noteCtrl.dispose();
    _mapController.dispose();
    super.dispose();
  }

  Future<void> _initScreen() async {
    final conn = await Connectivity().checkConnectivity();
    _isOnline = !conn.contains(ConnectivityResult.none);

    await _loadCachedRates();
    if (_isOnline) {
      unawaited(_syncRatesFromDjango());
      unawaited(_syncOfflineQueue());
    }
    await _useCurrentGpsAsOrigin(silent: true);
  }

  Future<void> _logout() async {
    _pollingTimer?.cancel();
    await _realtimeTracking.unsubscribe();
    await PassengerApiClient.clearSession();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const PhoneLoginScreen()),
      (_) => false,
    );
  }

  Future<void> _syncRatesFromDjango() async {
    try {
      final munisRes = await PassengerApiClient.get(
        '/geography/municipalities',
        auth: false,
      );
      if (munisRes.statusCode == 200) {
        final munis = jsonDecode(utf8.decode(munisRes.bodyBytes)) as List;
        if (munis.isNotEmpty) {
          _municipalityId = munis.first['id'] as int;
          _municipalityName = munis.first['name'].toString();
        }
      }

      final catRes = await PassengerApiClient.get(
        '/geography/offline-catalog/$_municipalityId',
        auth: false,
      );
      if (catRes.statusCode == 200) {
        await OfflineStore.saveCatalogRaw(utf8.decode(catRes.bodyBytes));
        await _loadCachedRates();
      }
    } catch (e) {
      debugPrint('Error sincronizando tarifas: $e');
    }
  }

  Future<void> _loadCachedRates() async {
    final pendingCount = await OfflineStore.pendingQueueCount();
    final catalog = await OfflineStore.loadCatalog();
    if (!mounted) return;
    setState(() {
      _pendingOfflineCount = pendingCount;
      if (catalog != null) {
        _municipalityId = catalog.municipalityId;
        _municipalityName = catalog.municipalityName;
        _rates = catalog.rates;
      }
    });
  }

  Future<void> _useCurrentGpsAsOrigin({bool silent = false}) async {
    if (mounted) setState(() => _locatingGps = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (!silent && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Activa el GPS de tu teléfono para ubicar tu punto.'),
            ),
          );
        }
        return;
      }

      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!silent && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Permite acceso a ubicación o toca directamente el mapa para fijar tu origen.',
              ),
            ),
          );
        }
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      final point = LatLng(pos.latitude, pos.longitude);
      final address = await GeocodingService.reverseGeocode(point);
      if (!mounted) return;
      setState(() {
        _originPlace = PlacePoint(
          address: address,
          lat: point.latitude,
          lng: point.longitude,
        );
        // Una vez fijado el origen, el próximo toque en el mapa fija el destino
        if (_destPlace == null) _pickingOriginOnMap = false;
      });
      try {
        _mapController.move(point, 15.0);
      } catch (_) {}
    } catch (e) {
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo obtener tu GPS: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _locatingGps = false);
    }
  }

  Future<void> _onMapTapped(LatLng point) async {
    if (_activeRideId != null) return;
    final settingOrigin = _pickingOriginOnMap;
    setState(() {
      _resolvingAddress = true;
      final temp = PlacePoint(
        address: 'Obteniendo dirección...',
        lat: point.latitude,
        lng: point.longitude,
      );
      if (settingOrigin) {
        _originPlace = temp;
      } else {
        _destPlace = temp;
      }
    });

    final address = await GeocodingService.reverseGeocode(point);
    if (!mounted) return;
    setState(() {
      _resolvingAddress = false;
      final resolved = PlacePoint(
        address: address,
        lat: point.latitude,
        lng: point.longitude,
      );
      if (settingOrigin) {
        _originPlace = resolved;
        if (_destPlace == null) _pickingOriginOnMap = false;
      } else {
        _destPlace = resolved;
      }
    });
  }

  Future<void> _openOriginPicker() async {
    final res = await PlaceSearchSheet.show(
      context,
      title: '¿Dónde te recogemos?',
      allowCurrentGps: true,
    );
    if (res == null || !mounted) return;
    if (res.useCurrentGps) {
      await _useCurrentGpsAsOrigin(silent: false);
    } else if (res.pickOnMap) {
      setState(() => _pickingOriginOnMap = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Toca cualquier punto en el mapa para fijar tu ORIGEN.'),
        ),
      );
    } else if (res.place != null) {
      setState(() => _originPlace = res.place);
      _mapController.move(res.place!.latLng, 15.0);
    }
  }

  Future<void> _openDestinationPicker() async {
    final res = await PlaceSearchSheet.show(
      context,
      title: '¿Hacia dónde vas?',
      allowCurrentGps: false,
    );
    if (res == null || !mounted) return;
    if (res.pickOnMap) {
      setState(() => _pickingOriginOnMap = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Toca cualquier punto en el mapa para fijar tu DESTINO.'),
        ),
      );
    } else if (res.place != null) {
      setState(() => _destPlace = res.place);
      _mapController.move(res.place!.latLng, 14.0);
    }
  }

  double _calculateEstimatedFare(String vehicleType) {
    final origin = _originPlace;
    final dest = _destPlace;
    if (origin == null) return 0.0;

    final rate = _rates.firstWhere(
      (r) => r.vehicleType == vehicleType,
      orElse: () => MunicipalRateModel(
        vehicleType: vehicleType,
        baseFare: 2.0,
        pricePerKm: 0.75,
        ruralSurcharge: 0.0,
      ),
    );

    double km = 3.0;
    if (dest != null) {
      const distCalc = Distance();
      final meters = distCalc.as(
        LengthUnit.Meter,
        origin.latLng,
        dest.latLng,
      );
      km = max(1.5, (meters / 1000.0) * 1.35);
    }
    final total = rate.baseFare + (km * rate.pricePerKm) + rate.ruralSurcharge;
    return double.parse(total.toStringAsFixed(2));
  }

  Future<void> _pickScheduleTime() async {
    final now = DateTime.now();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: _scheduledFor ?? now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 14)),
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(
        _scheduledFor ?? now.add(const Duration(minutes: 30)),
      ),
    );
    if (pickedTime == null || !mounted) return;
    setState(() {
      _scheduledFor = DateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        pickedTime.hour,
        pickedTime.minute,
      );
    });
  }

  Future<void> _requestRide() async {
    final origin = _originPlace;
    final dest = _destPlace;
    if (origin == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Selecciona tu ubicación de origen (GPS o toca el mapa).'),
        ),
      );
      return;
    }
    if (dest == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Selecciona tu destino (busca una dirección o toca el mapa).'),
        ),
      );
      return;
    }

    final fare = _calculateEstimatedFare(_selectedVehicle);
    final clientReqId =
        'p_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(9999)}';
    final payload = {
      'client_request_id': clientReqId,
      'municipality_id': _municipalityId,
      'vehicle_type': _selectedVehicle,
      'origin_lat': origin.lat,
      'origin_lng': origin.lng,
      'origin_address': origin.address,
      'origin_custom_note': _noteCtrl.text.trim(),
      'dest_lat': dest.lat,
      'dest_lng': dest.lng,
      'dest_address': dest.address,
      'dest_custom_note': '',
      'payment_method': _paymentMethod,
      'source_channel': 'app_online',
      if (_scheduledFor != null)
        'scheduled_for': _scheduledFor!.toUtc().toIso8601String(),
    };

    try {
      final res = await PassengerApiClient.post('/rides/request', body: payload);

      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        if (!mounted) return;
        final rideId = data['ride_id'] as int;
        setState(() {
          _activeRideId = rideId;
          _activeRideStatus = data['status'].toString();
          _activeRideFare = (data['estimated_fare'] as num).toDouble();
          _activeDriverName = null;
          _activeDriverPhone = null;
          _activeVehicleInfo = null;
          _driverLatLng = null;
          _scheduledFor = null;
        });
        _startLiveTracking(rideId);
        return;
      }

      if (res.statusCode == 401) {
        await _logout();
        return;
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red.shade700,
          content: Text(
            'No se pudo solicitar el viaje (HTTP ${res.statusCode}).',
          ),
        ),
      );
    } catch (_) {
      final count = await OfflineStore.enqueueRide(payload);
      if (!mounted) return;
      setState(() => _pendingOfflineCount = count);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.orange.shade800,
          content: Text(
            'Sin señal: Reserva guardada (\$${fare.toStringAsFixed(2)}). Se enviará automáticamente al tener internet.',
          ),
        ),
      );
    }
  }

  Future<void> _syncOfflineQueue() async {
    final queue = await OfflineStore.loadQueue();
    if (queue.isEmpty) return;

    try {
      final res = await PassengerApiClient.post(
        '/rides/sync-offline',
        body: {'rides': queue},
        timeout: const Duration(seconds: 8),
      );
      if (res.statusCode == 200) {
        await OfflineStore.clearQueue();
        if (!mounted) return;
        setState(() => _pendingOfflineCount = 0);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Colors.green,
            content: Text('¡Reservas offline sincronizadas con éxito!'),
          ),
        );
      }
    } catch (_) {}
  }

  void _startLiveTracking(int rideId) {
    _realtimeTracking.subscribeToRide(
      rideId,
      onDriverLocation: (latLng) {
        if (!mounted) return;
        setState(() => _driverLatLng = latLng);
      },
    );

    _pollingTimer?.cancel();
    _pollingTimer = Timer.periodic(const Duration(seconds: 4), (_) async {
      final currentId = _activeRideId;
      if (currentId == null) return;
      try {
        final res = await PassengerApiClient.get(
          '/rides/$currentId',
          timeout: const Duration(seconds: 5),
        );
        if (res.statusCode == 200 && mounted) {
          final data = jsonDecode(utf8.decode(res.bodyBytes));
          final driver = data['driver'] as Map<String, dynamic>?;
          final vehicle = driver?['vehicle'] as Map<String, dynamic>?;
          setState(() {
            _activeRideStatus = data['status']?.toString() ?? _activeRideStatus;
            if (data['final_fare'] != null) {
              _activeRideFare = (data['final_fare'] as num).toDouble();
            }
            if (driver != null) {
              _activeDriverName = driver['full_name']?.toString();
              _activeDriverPhone = driver['phone']?.toString();
              if (vehicle != null) {
                _activeVehicleInfo =
                    '${vehicle['brand_model']} (${vehicle['plate_number']})';
              }
              if (driver['current_lat'] != null &&
                  driver['current_lng'] != null) {
                _driverLatLng = LatLng(
                  (driver['current_lat'] as num).toDouble(),
                  (driver['current_lng'] as num).toDouble(),
                );
              }
            }
          });
          if (_activeRideStatus == 'completed' ||
              _activeRideStatus == 'cancelled') {
            _pollingTimer?.cancel();
            _realtimeTracking.unsubscribe();
          }
        }
      } catch (_) {}
    });
  }

  Future<void> _cancelActiveRide() async {
    final rideId = _activeRideId;
    if (rideId == null) return;
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancelar Viaje'),
        content: TextField(
          controller: reasonCtrl,
          decoration: const InputDecoration(
            labelText: 'Motivo (opcional)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Volver'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sí, cancelar'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirmed != true) return;

    try {
      final res = await PassengerApiClient.post(
        '/rides/$rideId/cancel',
        body: {'reason': reason},
      );
      if (res.statusCode == 200 && mounted) {
        _pollingTimer?.cancel();
        await _realtimeTracking.unsubscribe();
        if (!mounted) return;
        setState(() {
          _activeRideId = null;
          _activeRideStatus = '';
          _activeDriverName = null;
          _activeDriverPhone = null;
          _activeVehicleInfo = null;
          _driverLatLng = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Viaje cancelado correctamente.')),
        );
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('No se pudo cancelar (HTTP ${res.statusCode}).'),
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _showHistorySheet() async {
    try {
      final res = await PassengerApiClient.get('/passenger/rides');
      if (res.statusCode != 200 || !mounted) return;
      final data = jsonDecode(utf8.decode(res.bodyBytes));
      final rides = (data['rides'] as List<dynamic>?) ?? <dynamic>[];
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.65,
          builder: (ctx, scrollCtrl) => Column(
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Historial de Viajes',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
              Expanded(
                child: rides.isEmpty
                    ? const Center(
                        child: Text('Aún no tienes viajes registrados.'),
                      )
                    : ListView.separated(
                        controller: scrollCtrl,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: rides.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final r = rides[i] as Map<String, dynamic>;
                          final fare =
                              (r['final_fare'] ?? r['estimated_fare'] as num)
                                  .toDouble();
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              '${r['origin']} → ${r['destination']}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${_statusLabel(r['status'].toString())} • ${r['payment_method'] == 'cash' ? 'Efectivo' : 'Digital'}',
                            ),
                            trailing: Text(
                              '\$${fare.toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF059669),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      );
    } catch (_) {}
  }

  Future<void> _rateAndCloseRide(int stars, String claimText) async {
    _pollingTimer?.cancel();
    await _realtimeTracking.unsubscribe();
    if (_activeRideId != null) {
      try {
        await PassengerApiClient.post(
          '/rides/$_activeRideId/rate',
          body: {
            'stars': stars,
            'claim_description': claimText.isEmpty ? null : claimText,
          },
        );
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _activeRideId = null;
      _activeRideStatus = '';
      _activeDriverName = null;
      _activeDriverPhone = null;
      _activeVehicleInfo = null;
      _driverLatLng = null;
    });
  }

  void _showRatingDialog() {
    int selectedStars = 5;
    final claimCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: const Text('Calificar Servicio'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Total viaje: \$${_activeRideFare.toStringAsFixed(2)}'),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(5, (index) {
                  return IconButton(
                    icon: Icon(
                      index < selectedStars ? Icons.star : Icons.star_border,
                      color: Colors.amber,
                      size: 32,
                    ),
                    onPressed: () =>
                        setModalState(() => selectedStars = index + 1),
                  );
                }),
              ),
              TextField(
                controller: claimCtrl,
                decoration: const InputDecoration(
                  labelText: '¿Algún reclamo o comentario? (Opcional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () {
                final text = claimCtrl.text.trim();
                Navigator.pop(ctx);
                _rateAndCloseRide(selectedStars, text);
              },
              child: const Text('Finalizar y Enviar'),
            ),
          ],
        ),
      ),
    ).whenComplete(claimCtrl.dispose);
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'requested':
        return 'Buscando conductor...';
      case 'accepted':
        return 'Conductor en camino';
      case 'in_progress':
        return 'Viaje en curso';
      case 'completed':
        return 'Completado';
      case 'cancelled':
        return 'Cancelado';
      default:
        return status;
    }
  }

  @override
  Widget build(BuildContext context) {
    final centerPoint =
        _originPlace?.latLng ?? const LatLng(13.4833, -88.1833);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Container(
                color: BrandColors.pureWhite,
                padding: const EdgeInsets.all(2),
                child: Image.asset(
                  BrandColors.logoAsset,
                  width: 34,
                  height: 34,
                  fit: BoxFit.contain,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Hola, ${widget.fullName}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: BrandColors.pureWhite,
                    ),
                  ),
                  Text(
                    '${BrandColors.brandName} • $_municipalityName${_isOnline ? '' : ' (Offline)'}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: BrandColors.bananaYellow,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (_pendingOfflineCount > 0)
            IconButton(
              icon: Badge(
                label: Text('$_pendingOfflineCount'),
                child: const Icon(Icons.cloud_upload, color: Colors.orange),
              ),
              onPressed: _syncOfflineQueue,
              tooltip: 'Sincronizar reservas pendientes',
            ),
          IconButton(
            icon: const Icon(Icons.history),
            onPressed: _showHistorySheet,
            tooltip: 'Historial de viajes',
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: _logout,
            tooltip: 'Cerrar sesión',
          ),
        ],
      ),
      body: Column(
        children: [
          // Mapa interactivo: toca cualquier punto para fijar Origen o Destino
          SizedBox(
            height: 250,
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: centerPoint,
                    initialZoom: 14.0,
                    onTap: (_, latLng) => _onMapTapped(latLng),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.redtransporte.rural',
                    ),
                    MarkerLayer(
                      markers: [
                        if (_originPlace != null)
                          Marker(
                            point: _originPlace!.latLng,
                            width: 44,
                            height: 44,
                            child: const Icon(
                              Icons.location_on,
                              color: Colors.green,
                              size: 40,
                            ),
                          ),
                        if (_destPlace != null)
                          Marker(
                            point: _destPlace!.latLng,
                            width: 44,
                            height: 44,
                            child: const Icon(
                              Icons.flag,
                              color: Colors.red,
                              size: 36,
                            ),
                          ),
                        if (_driverLatLng != null)
                          Marker(
                            point: _driverLatLng!,
                            width: 42,
                            height: 42,
                            child: const Icon(
                              Icons.directions_car,
                              color: Colors.blue,
                              size: 36,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                if (_activeRideId == null)
                  Positioned(
                    top: 10,
                    left: 10,
                    child: Material(
                      elevation: 3,
                      borderRadius: BorderRadius.circular(24),
                      color: Colors.white.withValues(alpha: 0.95),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ChoiceChip(
                              label: const Text(
                                'Tocar: Origen',
                                style: TextStyle(fontSize: 12),
                              ),
                              selected: _pickingOriginOnMap,
                              onSelected: (_) =>
                                  setState(() => _pickingOriginOnMap = true),
                            ),
                            const SizedBox(width: 4),
                            ChoiceChip(
                              label: const Text(
                                'Tocar: Destino',
                                style: TextStyle(fontSize: 12),
                              ),
                              selected: !_pickingOriginOnMap,
                              onSelected: (_) =>
                                  setState(() => _pickingOriginOnMap = false),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_activeRideId == null)
                  Positioned(
                    bottom: 12,
                    right: 12,
                    child: FloatingActionButton.small(
                      heroTag: 'gps_btn',
                      onPressed: _locatingGps
                          ? null
                          : () => _useCurrentGpsAsOrigin(silent: false),
                      tooltip: 'Mi ubicación GPS',
                      child: _locatingGps
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.my_location),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: _activeRideId != null
                  ? _buildActiveRideCard()
                  : _buildBookingForm(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveRideCard() {
    final canCancel =
        _activeRideStatus == 'requested' || _activeRideStatus == 'accepted';
    final isCancelled = _activeRideStatus == 'cancelled';

    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Icon(
              isCancelled ? Icons.cancel_outlined : Icons.radar,
              size: 48,
              color: isCancelled ? Colors.red : const Color(0xFF10B981),
            ),
            const SizedBox(height: 12),
            Text(
              'Viaje #$_activeRideId — ${_statusLabel(_activeRideStatus)}',
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 6),
            Text(
              'Tarifa acordada: \$${_activeRideFare.toStringAsFixed(2)} (${_paymentMethod == 'cash' ? 'Efectivo' : 'Digital'})',
            ),
            if (_originPlace != null) ...[
              const SizedBox(height: 6),
              Text(
                '📍 ${_originPlace!.address}',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.black54),
              ),
            ],
            if (_activeDriverName != null) ...[
              const SizedBox(height: 10),
              Text(
                'Conductor: $_activeDriverName',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (_activeVehicleInfo != null)
                Text(
                  _activeVehicleInfo!,
                  style: const TextStyle(color: Colors.black54, fontSize: 13),
                ),
              if (_activeDriverPhone != null) ...[
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () =>
                          ContactLauncher.callPhone(_activeDriverPhone!),
                      icon: const Icon(Icons.phone, size: 18),
                      label: const Text('Llamar'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => ContactLauncher.openWhatsApp(
                        _activeDriverPhone!,
                        message:
                            'Hola $_activeDriverName, soy ${widget.fullName} (Viaje #$_activeRideId).',
                      ),
                      icon: const Icon(
                        Icons.chat,
                        size: 18,
                        color: Colors.green,
                      ),
                      label: const Text('WhatsApp'),
                    ),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 18),
            if (isCancelled)
              FilledButton(
                onPressed: () => setState(() {
                  _activeRideId = null;
                  _activeRideStatus = '';
                  _activeDriverName = null;
                  _activeDriverPhone = null;
                  _activeVehicleInfo = null;
                  _driverLatLng = null;
                }),
                child: const Text('Pedir Otro Transporte'),
              )
            else ...[
              FilledButton.icon(
                onPressed: _showRatingDialog,
                icon: const Icon(Icons.check_circle),
                label: const Text('Finalizar Viaje y Calificar'),
              ),
              if (canCancel) ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: _cancelActiveRide,
                  icon: const Icon(Icons.close, color: Colors.red),
                  label: const Text(
                    'Cancelar Viaje',
                    style: TextStyle(color: Colors.red),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLocationTile({
    required String label,
    required IconData icon,
    required Color iconColor,
    required String valueText,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon, color: iconColor),
          suffixIcon: const Icon(Icons.search),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Text(
          valueText,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  Widget _buildBookingForm() {
    final sched = _scheduledFor;
    final schedLabel = sched == null
        ? 'Ahora mismo (inmediato)'
        : 'Programado: ${sched.day.toString().padLeft(2, '0')}/${sched.month.toString().padLeft(2, '0')} ${sched.hour.toString().padLeft(2, '0')}:${sched.minute.toString().padLeft(2, '0')}';
    final canSubmit =
        _originPlace != null && _destPlace != null && !_resolvingAddress;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildLocationTile(
          label: 'Tu ubicación de recogida (GPS o toca el mapa)',
          icon: Icons.location_on,
          iconColor: Colors.green,
          valueText: _originPlace?.address ??
              (_locatingGps
                  ? 'Obteniendo tu ubicación GPS...'
                  : 'Toca aquí o toca el mapa para fijar tu origen'),
          onTap: _openOriginPicker,
        ),
        const SizedBox(height: 12),
        _buildLocationTile(
          label: 'Destino (busca cualquier lugar o toca el mapa)',
          icon: Icons.flag,
          iconColor: Colors.red,
          valueText: _destPlace?.address ??
              'Toca aquí para buscar dirección o marca en el mapa',
          onTap: _openDestinationPicker,
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _noteCtrl,
          decoration: InputDecoration(
            labelText: 'Seña adicional (Ej. Portón azul frente a tienda)',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _pickScheduleTime,
                icon: const Icon(Icons.schedule),
                label: Text(schedLabel, overflow: TextOverflow.ellipsis),
              ),
            ),
            if (_scheduledFor != null)
              IconButton(
                icon: const Icon(Icons.clear),
                tooltip: 'Cambiar a inmediato',
                onPressed: () => setState(() => _scheduledFor = null),
              ),
          ],
        ),
        const SizedBox(height: 16),
        const Text(
          '🚗 Elige tipo de transporte',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _vehicleCard('moto', 'Moto', Icons.two_wheeler),
            const SizedBox(width: 8),
            _vehicleCard('auto', 'Auto', Icons.directions_car),
            const SizedBox(width: 8),
            _vehicleCard('pickup', 'Pick-up', Icons.local_shipping),
          ],
        ),
        const SizedBox(height: 16),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(
              value: 'cash',
              label: Text('Efectivo'),
              icon: Icon(Icons.payments_outlined),
            ),
            ButtonSegment(
              value: 'digital',
              label: Text('Digital'),
              icon: Icon(Icons.credit_card),
            ),
          ],
          selected: {_paymentMethod},
          onSelectionChanged: (set) =>
              setState(() => _paymentMethod = set.first),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: canSubmit ? _requestRide : null,
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Text(
            canSubmit
                ? 'Solicitar Transporte (\$${_calculateEstimatedFare(_selectedVehicle).toStringAsFixed(2)})'
                : 'Fija tu Origen y Destino para solicitar',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }

  Widget _vehicleCard(String type, String title, IconData icon) {
    final isSelected = _selectedVehicle == type;
    final price = _calculateEstimatedFare(type);
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _selectedVehicle = type),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isSelected
                ? BrandColors.bananaYellow.withValues(alpha: 0.30)
                : BrandColors.pureWhite,
            border: Border.all(
              color: isSelected ? BrandColors.matteBlack : Colors.grey.shade300,
              width: 2,
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                color: isSelected ? BrandColors.matteBlack : Colors.black54,
                size: 28,
              ),
              const SizedBox(height: 4),
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                  color: BrandColors.matteBlack,
                ),
              ),
              Text(
                '\$${price.toStringAsFixed(2)}',
                style: const TextStyle(
                  color: BrandColors.leafGreen,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
