import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api_client.dart';
import '../../core/brand_theme.dart';
import '../../core/contact_launcher.dart';
import '../../core/driver_location_service.dart';
import '../../core/routing_service.dart';
import '../auth/driver_phone_auth_screen.dart';
import 'wallet_sheet.dart';

class DriverDashboardScreen extends StatefulWidget {
  final int userId;
  final String phone;
  final String fullName;
  const DriverDashboardScreen({
    super.key,
    required this.userId,
    required this.phone,
    required this.fullName,
  });

  @override
  State<DriverDashboardScreen> createState() => _DriverDashboardScreenState();
}

class _DriverDashboardScreenState extends State<DriverDashboardScreen> {
  final MapController _mapController = MapController();
  final DriverLocationService _locationService = DriverLocationService();

  bool _isOnline = false;
  bool _canAcceptRides = false;
  bool _checkingApproval = true;
  String _approvalStatus = 'pending';
  double _walletBalance = 0.0;
  double _creditLimit = 10.0;
  String? _blockReason;
  LatLng? _myCurrentLocation;

  var _availableRides = <dynamic>[];
  final Set<int> _rejectedRideIds = <int>{};
  Map<String, dynamic>? _activeRide;
  Timer? _pollTimer;

  bool _startingRide = false;
  bool _completingRide = false;
  bool _mapExpanded = false;
  bool _loadingRoute = false;
  RouteResult? _activeRoute;
  DateTime? _lastRouteFetchAt;
  LatLng? _lastRouteTarget;

  @override
  void initState() {
    super.initState();
    _refreshDriverProfileAndRides();
    _pollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_canAcceptRides && _isOnline && _activeRide == null) {
        _fetchAvailableRides();
      }
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _locationService.stop();
    _mapController.dispose();
    super.dispose();
  }

  Future<void> _syncGpsStreaming() async {
    final activeId = _activeRide?['ride_id'] as int?;
    if ((_canAcceptRides && _isOnline) || activeId != null) {
      await _locationService.start(
        activeRideId: activeId,
        onLocationUpdate: (latLng) {
          if (!mounted) return;
          setState(() => _myCurrentLocation = latLng);
          if (_activeRide != null) {
            _updateActiveRoute();
          }
        },
      );
      _locationService.setActiveRide(activeId);
    } else {
      await _locationService.stop();
    }
  }

  LatLng? _currentNavigationTarget() {
    final ride = _activeRide;
    if (ride == null) return null;
    final isInProgress = ride['status']?.toString() == 'in_progress';
    final lat = isInProgress
        ? (ride['dest_lat'] as num?)?.toDouble()
        : (ride['origin_lat'] as num?)?.toDouble();
    final lng = isInProgress
        ? (ride['dest_lng'] as num?)?.toDouble()
        : (ride['origin_lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return null;
    return LatLng(lat, lng);
  }

  Future<void> _updateActiveRoute({bool force = false}) async {
    final target = _currentNavigationTarget();
    if (target == null) {
      if (_activeRoute != null && mounted) {
        setState(() => _activeRoute = null);
      }
      return;
    }

    LatLng? start = _myCurrentLocation;
    if (start == null && _activeRide != null) {
      final isInProgress = _activeRide!['status']?.toString() == 'in_progress';
      if (isInProgress &&
          _activeRide!['origin_lat'] != null &&
          _activeRide!['origin_lng'] != null) {
        start = LatLng(
          (_activeRide!['origin_lat'] as num).toDouble(),
          (_activeRide!['origin_lng'] as num).toDouble(),
        );
      }
    }
    if (start == null) return;

    final now = DateTime.now();
    final targetChanged =
        _lastRouteTarget == null ||
        (_lastRouteTarget!.latitude - target.latitude).abs() > 0.0001 ||
        (_lastRouteTarget!.longitude - target.longitude).abs() > 0.0001;

    if (!force &&
        !targetChanged &&
        _lastRouteFetchAt != null &&
        now.difference(_lastRouteFetchAt!) < const Duration(seconds: 15)) {
      return;
    }
    if (_loadingRoute) return;

    _lastRouteFetchAt = now;
    _lastRouteTarget = target;
    if (mounted) setState(() => _loadingRoute = true);

    final result = await RoutingService.fetchDrivingRoute(start, target);
    if (!mounted) return;
    setState(() {
      _activeRoute = result;
      _loadingRoute = false;
    });
  }

  void _fitMapToActiveRoute() {
    final points = <LatLng>[];
    if (_activeRoute != null && _activeRoute!.points.isNotEmpty) {
      points.addAll(_activeRoute!.points);
    } else {
      if (_myCurrentLocation != null) points.add(_myCurrentLocation!);
      final target = _currentNavigationTarget();
      if (target != null) points.add(target);
    }
    if (points.isEmpty) return;
    try {
      if (points.length == 1) {
        _mapController.move(points.first, 15.0);
      } else {
        final bounds = LatLngBounds.fromPoints(points);
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.fromLTRB(36, 56, 36, 36),
            maxZoom: 16.5,
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _logout() async {
    _pollTimer?.cancel();
    await _locationService.stop();
    await DriverApiClient.clearSession();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const DriverPhoneAuthScreen()),
      (_) => false,
    );
  }

  Future<void> _toggleOnline(bool val) async {
    if (!_canAcceptRides) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.orange.shade800,
          content: Text(
            _blockReason ??
                'Tu cuenta y vehículo deben estar aprobados antes de conectarte.',
          ),
        ),
      );
      return;
    }

    setState(() => _isOnline = val);
    try {
      final res = await DriverApiClient.post(
        '/driver/status',
        body: {
          'is_online': val,
          if (_myCurrentLocation != null) ...{
            'current_lat': _myCurrentLocation!.latitude,
            'current_lng': _myCurrentLocation!.longitude,
          },
        },
        timeout: const Duration(seconds: 5),
      );
      if (res.statusCode == 401) {
        await _logout();
        return;
      }
      if (res.statusCode == 403 && mounted) {
        String msg = 'Cuenta no habilitada para buscar viajes.';
        try {
          final body = jsonDecode(utf8.decode(res.bodyBytes));
          if (body is Map && body['detail'] != null) {
            msg = body['detail'].toString();
          }
        } catch (_) {}
        setState(() {
          _isOnline = false;
          _canAcceptRides = false;
          _blockReason = msg;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red.shade700, content: Text(msg)),
        );
        await _syncGpsStreaming();
        return;
      }
      await _syncGpsStreaming();
      if (val && _activeRide == null) {
        await _fetchAvailableRides();
      }
    } catch (_) {}
  }

  Future<void> _refreshDriverProfileAndRides() async {
    if (mounted) setState(() => _checkingApproval = true);
    try {
      final res = await DriverApiClient.get('/auth/me');
      if (res.statusCode == 401) {
        await _logout();
        return;
      }
      if (res.statusCode == 200 && mounted) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        final dp = data['driver_profile'];
        if (dp != null) {
          final approvedTypes =
              (dp['approved_vehicle_types'] as List<dynamic>?) ?? <dynamic>[];
          final canAccept =
              dp['can_accept_rides'] == true ||
              (dp['approval_status'] == 'approved' && approvedTypes.isNotEmpty);
          setState(() {
            _approvalStatus = dp['approval_status']?.toString() ?? 'pending';
            _canAcceptRides = canAccept;
            _isOnline = canAccept && dp['is_online'] == true;
            _walletBalance = (dp['wallet_balance'] as num).toDouble();
            _creditLimit = (dp['credit_limit'] as num?)?.toDouble() ?? 10.0;
            _blockReason = dp['block_reason']?.toString();
            if (!canAccept) {
              _availableRides = <dynamic>[];
            }
          });
        }
      }
      if (_canAcceptRides) {
        await _fetchAvailableRides();
      }
      await _syncGpsStreaming();
    } catch (_) {
    } finally {
      if (mounted) setState(() => _checkingApproval = false);
    }
  }

  Future<void> _fetchAvailableRides() async {
    if (!_canAcceptRides) return;
    try {
      final res = await DriverApiClient.get('/driver/available-rides');
      if (res.statusCode == 401) {
        await _logout();
        return;
      }
      if (res.statusCode == 200 && mounted) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        final serverActive = data['active_ride'] as Map<String, dynamic>?;
        final rawRides = (data['rides'] as List<dynamic>?) ?? <dynamic>[];
        final err = data['error']?.toString();
        setState(() {
          _blockReason = err;
          if (err != null && err.isNotEmpty) {
            _canAcceptRides = false;
            _isOnline = false;
            _availableRides = <dynamic>[];
          } else if (serverActive != null) {
            _activeRide = serverActive;
            _availableRides = <dynamic>[];
          } else {
            _availableRides = rawRides
                .where((r) => !_rejectedRideIds.contains(r['ride_id']))
                .toList();
          }
        });
        _locationService.setActiveRide(serverActive?['ride_id'] as int?);
        if (serverActive != null) {
          await _updateActiveRoute(force: true);
          _fitMapToActiveRoute();
        }
      }
    } catch (_) {}
  }

  Future<void> _acceptRide(Map<String, dynamic> ride) async {
    if (!_canAcceptRides) return;
    try {
      final res = await DriverApiClient.post('/rides/${ride['ride_id']}/accept');
      if (res.statusCode == 401) {
        await _logout();
        return;
      }
      if (res.statusCode == 200 && mounted) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        if (data['success'] == true) {
          final accepted = Map<String, dynamic>.from(ride);
          accepted['status'] = 'accepted';
          setState(() {
            _activeRide = accepted;
            _availableRides.clear();
          });
          await _syncGpsStreaming();
          await _updateActiveRoute(force: true);
          _fitMapToActiveRoute();
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(data['message'] ?? 'No disponible')),
          );
          _fetchAvailableRides();
        }
      }
    } catch (_) {}
  }

  void _rejectRide(int rideId) {
    setState(() {
      _rejectedRideIds.add(rideId);
      _availableRides.removeWhere((r) => r['ride_id'] == rideId);
    });
  }

  Future<void> _startActiveRide() async {
    if (_activeRide == null || _startingRide) return;
    final rideId = _activeRide!['ride_id'];
    setState(() => _startingRide = true);
    try {
      final res = await DriverApiClient.post('/rides/$rideId/start');
      if (res.statusCode == 401) {
        await _logout();
        return;
      }
      if (res.statusCode == 200 && mounted) {
        setState(() {
          _activeRide = Map<String, dynamic>.from(_activeRide!)
            ..['status'] = 'in_progress';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: BrandColors.leafGreen,
            content: Text('Viaje iniciado. ¡Buen camino!'),
          ),
        );
        await _updateActiveRoute(force: true);
        _fitMapToActiveRoute();
      } else if (mounted) {
        String errMsg = 'Error al iniciar viaje (HTTP ${res.statusCode}).';
        try {
          final body = jsonDecode(utf8.decode(res.bodyBytes));
          if (body is Map && body['detail'] != null) {
            errMsg = body['detail'].toString();
          }
        } catch (_) {}
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red.shade700, content: Text(errMsg)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red.shade700,
            content: const Text(
              'Sin conexión al iniciar viaje. Intenta de nuevo.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _startingRide = false);
    }
  }

  Future<void> _cancelActiveRide() async {
    if (_activeRide == null) return;
    final rideId = _activeRide!['ride_id'];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancelar Viaje'),
        content: const Text(
          '¿Seguro que deseas cancelar este viaje antes de iniciarlo?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Volver'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancelar Viaje'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final res = await DriverApiClient.post(
        '/rides/$rideId/cancel',
        body: {'reason': 'Cancelado por el conductor'},
      );
      if (res.statusCode == 200 && mounted) {
        setState(() {
          _activeRide = null;
          _activeRoute = null;
          _mapExpanded = false;
        });
        _locationService.setActiveRide(null);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Viaje cancelado.')),
        );
        _fetchAvailableRides();
      }
    } catch (_) {}
  }

  Future<void> _showDriverHistorySheet() async {
    try {
      final res = await DriverApiClient.get('/driver/rides');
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
                  'Historial de Viajes Realizados',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
              Expanded(
                child: rides.isEmpty
                    ? const Center(child: Text('Aún no tienes viajes realizados.'))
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
                              '${r['passenger_name']} • ${r['payment_method'] == 'cash' ? 'Efectivo' : 'Digital'} • ${r['status']}',
                            ),
                            trailing: Text(
                              '\$${fare.toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.green,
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

  Future<void> _completeActiveRide() async {
    if (_activeRide == null || _completingRide) return;
    final rideId = _activeRide!['ride_id'];
    setState(() => _completingRide = true);
    try {
      final res = await DriverApiClient.post(
        '/rides/$rideId/complete',
        body: {},
        timeout: const Duration(seconds: 15),
      );
      if (res.statusCode == 401) {
        await _logout();
        return;
      }
      if (res.statusCode == 200 && mounted) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        final method = data['payment_method']?.toString() ?? 'cash';
        final finalFare = (data['final_fare'] as num).toDouble();
        final commission = (data['commission'] as num).toDouble();
        final net = (data['driver_net_earning'] as num).toDouble();
        setState(() {
          if (data['wallet_balance'] != null) {
            _walletBalance = (data['wallet_balance'] as num).toDouble();
          }
          _activeRide = null;
          _activeRoute = null;
          _mapExpanded = false;
        });
        _locationService.setActiveRide(null);
        final msg = method == 'cash'
            ? 'Viaje completado (Efectivo \$${finalFare.toStringAsFixed(2)}). Comisión descontada: -\$${commission.toStringAsFixed(2)}'
            : 'Viaje completado (Digital). Ganancia acreditada: +\$${net.toStringAsFixed(2)}';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: BrandColors.leafGreen, content: Text(msg)),
        );
        _refreshDriverProfileAndRides();
      } else if (mounted) {
        String errMsg = 'No se pudo finalizar el viaje (HTTP ${res.statusCode}).';
        try {
          final body = jsonDecode(utf8.decode(res.bodyBytes));
          if (body is Map && body['detail'] != null) {
            errMsg = body['detail'].toString();
          }
        } catch (_) {}
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red.shade700, content: Text(errMsg)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red.shade700,
            content: const Text(
              'Error de conexión al finalizar el viaje. Verifica tu señal e intenta de nuevo.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _completingRide = false);
    }
  }

  Future<void> _showNavigationOptionsSheet({
    required double lat,
    required double lng,
    required String destinationLabel,
    required bool isInProgress,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Text(
                isInProgress
                    ? 'Navegar hacia el Destino'
                    : 'Navegar hacia el Pasajero',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                destinationLabel,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.black54, fontSize: 13),
              ),
              const SizedBox(height: 12),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                tileColor: BrandColors.bananaYellow.withValues(alpha: 0.22),
                leading: const CircleAvatar(
                  backgroundColor: BrandColors.matteBlack,
                  foregroundColor: BrandColors.bananaYellow,
                  child: Icon(Icons.alt_route),
                ),
                title: const Text(
                  'Ruta aquí en BananaGo (OpenStreetMap)',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: const Text(
                  'Recomendado: traza la ruta por carretera sin salir de la app',
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  setState(() => _mapExpanded = true);
                  await _updateActiveRoute(force: true);
                  _fitMapToActiveRoute();
                },
              ),
              const SizedBox(height: 6),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFF33CCFF),
                  foregroundColor: BrandColors.matteBlack,
                  child: Icon(Icons.navigation_rounded),
                ),
                title: const Text(
                  'Waze',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text('Navegación guiada por voz y tráfico'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final ok = await ContactLauncher.openWazeNavigation(lat, lng);
                  if (!ok && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'No se pudo abrir Waze. Prueba otra app GPS o el mapa interno.',
                        ),
                      ),
                    );
                  }
                },
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: BrandColors.leafGreen,
                  foregroundColor: BrandColors.pureWhite,
                  child: Icon(Icons.map_outlined),
                ),
                title: const Text(
                  'Otra App GPS (OsmAnd, Organic Maps, etc.)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Abre cualquier mapa instalado en tu teléfono (incluye offline)',
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final ok = await ContactLauncher.openNativeGeoMap(
                    lat,
                    lng,
                    label: destinationLabel,
                  );
                  if (!ok && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'No se encontró otra aplicación de mapas instalada.',
                        ),
                      ),
                    );
                  }
                },
              ),
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: Colors.grey.shade200,
                  foregroundColor: Colors.black87,
                  child: const Icon(Icons.pin_drop_outlined),
                ),
                title: const Text('Google Maps (alternativa)'),
                subtitle: const Text('Abrir navegación externa en Google Maps'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final ok = await ContactLauncher.openGoogleMapsNavigation(
                    lat,
                    lng,
                  );
                  if (!ok && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('No se pudo abrir Google Maps.'),
                      ),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final originLat =
        (_activeRide?['origin_lat'] as num?)?.toDouble() ??
        _myCurrentLocation?.latitude ??
        13.4833;
    final originLng =
        (_activeRide?['origin_lng'] as num?)?.toDouble() ??
        _myCurrentLocation?.longitude ??
        -88.1833;

    return Scaffold(
      appBar: AppBar(
        title: GestureDetector(
          onTap: () => WalletSheet.show(context),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  color: BrandColors.pureWhite,
                  padding: const EdgeInsets.all(2),
                  child: Image.asset(
                    BrandColors.logoAsset,
                    width: 32,
                    height: 32,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.fullName,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: BrandColors.pureWhite,
                      ),
                    ),
                    Text(
                      'Billetera: \$${_walletBalance.toStringAsFixed(2)} (Lím. -\$${_creditLimit.toStringAsFixed(0)})',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: _walletBalance >= 0
                            ? BrandColors.bananaYellow
                            : Colors.orange.shade300,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          Row(
            children: [
              Text(
                !_canAcceptRides
                    ? 'Bloqueado'
                    : (_isOnline ? 'En Línea' : 'Offline'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: !_canAcceptRides ? Colors.grey : null,
                ),
              ),
              Switch(
                value: _canAcceptRides && _isOnline,
                onChanged: _canAcceptRides ? _toggleOnline : null,
              ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.account_balance_wallet_outlined),
            onPressed: () => WalletSheet.show(context),
            tooltip: 'Ver billetera y movimientos',
          ),
          IconButton(
            icon: const Icon(Icons.history),
            onPressed: _showDriverHistorySheet,
            tooltip: 'Historial de viajes',
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _refreshDriverProfileAndRides,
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
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            height: _activeRide != null && _mapExpanded ? 360 : 215,
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: LatLng(originLat, originLng),
                    initialZoom: 13.5,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.redtransporte.driver',
                    ),
                    if (_activeRoute != null &&
                        _activeRoute!.points.length >= 2)
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: _activeRoute!.points,
                            strokeWidth: 7.5,
                            color: BrandColors.matteBlack,
                          ),
                          Polyline(
                            points: _activeRoute!.points,
                            strokeWidth: 4.5,
                            color: _activeRide?['status'] == 'in_progress'
                                ? BrandColors.leafGreen
                                : BrandColors.bananaYellow,
                          ),
                        ],
                      ),
                    MarkerLayer(
                      markers: [
                        if (_myCurrentLocation != null)
                          Marker(
                            point: _myCurrentLocation!,
                            width: 40,
                            height: 40,
                            child: const Icon(
                              Icons.directions_car,
                              color: BrandColors.matteBlack,
                              size: 36,
                            ),
                          ),
                        if (_activeRide != null &&
                            _activeRide!['origin_lat'] != null)
                          Marker(
                            point: LatLng(
                              (_activeRide!['origin_lat'] as num).toDouble(),
                              (_activeRide!['origin_lng'] as num).toDouble(),
                            ),
                            width: 40,
                            height: 40,
                            child: const Icon(
                              Icons.location_on,
                              color: BrandColors.leafGreen,
                              size: 38,
                            ),
                          ),
                        if (_activeRide != null &&
                            _activeRide!['dest_lat'] != null)
                          Marker(
                            point: LatLng(
                              (_activeRide!['dest_lat'] as num).toDouble(),
                              (_activeRide!['dest_lng'] as num).toDouble(),
                            ),
                            width: 40,
                            height: 40,
                            child: const Icon(
                              Icons.flag,
                              color: Colors.red,
                              size: 36,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                if (_activeRide != null &&
                    (_activeRoute != null || _loadingRoute))
                  Positioned(
                    top: 8,
                    left: 8,
                    right: 8,
                    child: Material(
                      color: BrandColors.matteBlack.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(12),
                      elevation: 3,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: _loadingRoute && _activeRoute == null
                            ? const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: BrandColors.bananaYellow,
                                    ),
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    'Calculando ruta por carretera...',
                                    style: TextStyle(
                                      color: BrandColors.pureWhite,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(
                                        Icons.alt_route,
                                        color: BrandColors.bananaYellow,
                                        size: 18,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '${_activeRoute!.distanceKm.toStringAsFixed(1)} km • ~${_activeRoute!.durationMinutes} min',
                                        style: const TextStyle(
                                          color: BrandColors.bananaYellow,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                      const Spacer(),
                                      if (_activeRoute!.isFallback)
                                        const Text(
                                          'Offline',
                                          style: TextStyle(
                                            color: Colors.orangeAccent,
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (_activeRoute!.nextInstruction != null) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      _activeRoute!.nextInstruction!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: BrandColors.pureWhite,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                      ),
                    ),
                  ),
                if (_activeRide != null)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FloatingActionButton.small(
                          heroTag: 'recenter_route',
                          backgroundColor: BrandColors.matteBlack,
                          foregroundColor: BrandColors.bananaYellow,
                          tooltip: 'Recalcular y centrar ruta',
                          onPressed: () async {
                            await _updateActiveRoute(force: true);
                            _fitMapToActiveRoute();
                          },
                          child: const Icon(Icons.my_location, size: 18),
                        ),
                        const SizedBox(height: 6),
                        FloatingActionButton.small(
                          heroTag: 'toggle_expand_map',
                          backgroundColor: BrandColors.pureWhite,
                          foregroundColor: BrandColors.matteBlack,
                          tooltip: _mapExpanded
                              ? 'Reducir mapa'
                              : 'Ampliar mapa',
                          onPressed: () {
                            setState(() => _mapExpanded = !_mapExpanded);
                            Future.delayed(
                              const Duration(milliseconds: 250),
                              _fitMapToActiveRoute,
                            );
                          },
                          child: Icon(
                            _mapExpanded
                                ? Icons.fullscreen_exit
                                : Icons.fullscreen,
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _activeRide != null
                ? _buildActiveTripPanel()
                : (!_canAcceptRides
                      ? _buildBlockedApprovalPanel()
                      : _buildRequestsList()),
          ),
        ],
      ),
    );
  }

  Widget _buildBlockedApprovalPanel() {
    final isSuspended = _approvalStatus == 'suspended';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isSuspended
                      ? Icons.block_rounded
                      : Icons.hourglass_top_rounded,
                  size: 56,
                  color: isSuspended ? Colors.red : Colors.amber.shade800,
                ),
                const SizedBox(height: 12),
                Text(
                  isSuspended
                      ? 'Cuenta Suspendida'
                      : 'Búsqueda de Viajes Bloqueada',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _blockReason ??
                      'Tu perfil y vehículo están pendientes de revisión. No podrás conectarte ni buscar viajes hasta que el administrador apruebe tu cuenta.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.black54),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _checkingApproval
                      ? null
                      : _refreshDriverProfileAndRides,
                  icon: _checkingApproval
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : const Icon(Icons.refresh),
                  label: const Text('Verificar Estado de Aprobación'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveTripPanel() {
    final status = _activeRide!['status']?.toString() ?? 'accepted';
    final isInProgress = status == 'in_progress';
    final passengerPhone = _activeRide!['passenger_phone']?.toString() ?? '';
    final passengerName = _activeRide!['passenger_name']?.toString() ?? '';
    final navLat = isInProgress
        ? (_activeRide!['dest_lat'] as num?)?.toDouble()
        : (_activeRide!['origin_lat'] as num?)?.toDouble();
    final navLng = isInProgress
        ? (_activeRide!['dest_lng'] as num?)?.toDouble()
        : (_activeRide!['origin_lng'] as num?)?.toDouble();

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Card(
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Chip(
                      label: Text(
                        isInProgress ? 'VIAJE EN CURSO' : 'EN CAMINO A RECOGER',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    Text(
                      '\$${(_activeRide!['estimated_fare'] as num).toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: Colors.green,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Pasajero: $passengerName ($passengerPhone)',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: passengerPhone.isEmpty
                            ? null
                            : () => ContactLauncher.callPhone(passengerPhone),
                        icon: const Icon(Icons.phone, size: 18),
                        label: const Text('Llamar'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: passengerPhone.isEmpty
                            ? null
                            : () => ContactLauncher.openWhatsApp(
                                passengerPhone,
                                message:
                                    'Hola $passengerName, soy tu conductor ${widget.fullName}, voy en camino a ${_activeRide!['origin']}.',
                              ),
                        icon: const Icon(
                          Icons.chat,
                          size: 18,
                          color: Colors.green,
                        ),
                        label: const Text('WhatsApp'),
                      ),
                    ),
                  ],
                ),
                if (navLat != null && navLng != null) ...[
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: () => _showNavigationOptionsSheet(
                      lat: navLat,
                      lng: navLng,
                      destinationLabel: isInProgress
                          ? (_activeRide!['destination']?.toString() ??
                                'Destino')
                          : (_activeRide!['origin']?.toString() ?? 'Pasajero'),
                      isInProgress: isInProgress,
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: BrandColors.matteBlack,
                      foregroundColor: BrandColors.bananaYellow,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    icon: const Icon(Icons.navigation_rounded),
                    label: Text(
                      isInProgress
                          ? 'Navegar al Destino (Mapa / Waze / Otra App)'
                          : 'Cómo llegar al Pasajero (Mapa / Waze / Otra App)',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Text('📍 Recoger en: ${_activeRide!['origin']}'),
                if ((_activeRide!['origin_note'] ?? '').toString().isNotEmpty)
                  Text(
                    '   Seña: ${_activeRide!['origin_note']}',
                    style: const TextStyle(color: Colors.black54),
                  ),
                const SizedBox(height: 4),
                Text('🏁 Destino: ${_activeRide!['destination']}'),
                const SizedBox(height: 4),
                Text(
                  '💳 Pago: ${_activeRide!['payment_method'] == 'cash' ? 'Efectivo' : 'Digital'}',
                ),
                const SizedBox(height: 16),
                if (!isInProgress) ...[
                  FilledButton.icon(
                    onPressed: _startingRide ? null : _startActiveRide,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 15),
                    ),
                    icon: _startingRide
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: BrandColors.matteBlack,
                            ),
                          )
                        : const Icon(Icons.play_arrow_rounded),
                    label: Text(
                      _startingRide
                          ? 'Iniciando Viaje...'
                          : 'Pasajero a Bordo — Iniciar Viaje',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextButton.icon(
                    onPressed: _startingRide ? null : _cancelActiveRide,
                    icon: const Icon(Icons.close, color: Colors.red),
                    label: const Text(
                      'Cancelar Viaje',
                      style: TextStyle(color: Colors.red),
                    ),
                  ),
                ] else
                  FilledButton.icon(
                    onPressed: _completingRide ? null : _completeActiveRide,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      backgroundColor: BrandColors.leafGreen,
                      foregroundColor: BrandColors.pureWhite,
                    ),
                    icon: _completingRide
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: BrandColors.pureWhite,
                            ),
                          )
                        : const Icon(Icons.check_circle),
                    label: Text(
                      _completingRide
                          ? 'Finalizando Viaje...'
                          : 'Finalizar Viaje y Cobrar',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRequestsList() {
    if (!_isOnline) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.power_settings_new, size: 48, color: Colors.grey),
              const SizedBox(height: 12),
              const Text(
                'Estás desconectado.',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
              const SizedBox(height: 6),
              const Text(
                'Activa el interruptor superior o pulsa el botón para comenzar a recibir viajes.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.black54),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _canAcceptRides ? () => _toggleOnline(true) : null,
                icon: const Icon(Icons.wifi),
                label: const Text('Conectarme y Buscar Viajes'),
              ),
            ],
          ),
        ),
      );
    }
    if (_availableRides.isEmpty) {
      return const Center(
        child: Text('Buscando solicitudes de pasajeros en tu municipio...'),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _availableRides.length,
      itemBuilder: (ctx, i) {
        final r = _availableRides[i] as Map<String, dynamic>;
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Viaje #${r['ride_id']} • ${r['vehicle_type'].toString().toUpperCase()}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      '\$${(r['estimated_fare'] as num).toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: Colors.green,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text('📍 Origen: ${r['origin']}'),
                if ((r['origin_note'] ?? '').toString().isNotEmpty)
                  Text(
                    '   Seña: ${r['origin_note']}',
                    style: const TextStyle(color: Colors.black54, fontSize: 12),
                  ),
                Text('🏁 Destino: ${r['destination']}'),
                Text(
                  '💳 Pago: ${r['payment_method'] == 'cash' ? 'Efectivo' : 'Digital'}',
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _rejectRide(r['ride_id'] as int),
                        child: const Text('Rechazar'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => _acceptRide(r),
                        child: const Text('Aceptar Viaje'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
