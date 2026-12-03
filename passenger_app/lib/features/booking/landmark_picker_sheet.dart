import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../data/models.dart';

class LandmarkPickerSheet extends StatefulWidget {
  final String title;
  final List<RuralLandmark> landmarks;
  final List<String> cantons;
  final int? selectedId;

  const LandmarkPickerSheet({
    super.key,
    required this.title,
    required this.landmarks,
    required this.cantons,
    this.selectedId,
  });

  static Future<RuralLandmark?> show(
    BuildContext context, {
    required String title,
    required List<RuralLandmark> landmarks,
    required List<String> cantons,
    int? selectedId,
  }) {
    return showModalBottomSheet<RuralLandmark>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => LandmarkPickerSheet(
        title: title,
        landmarks: landmarks,
        cantons: cantons,
        selectedId: selectedId,
      ),
    );
  }

  @override
  State<LandmarkPickerSheet> createState() => _LandmarkPickerSheetState();
}

class _LandmarkPickerSheetState extends State<LandmarkPickerSheet> {
  final _searchCtrl = TextEditingController();
  String? _selectedCanton;
  bool _locating = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  IconData _categoryIcon(String category) {
    switch (category) {
      case 'iglesia':
        return Icons.church_outlined;
      case 'escuela':
        return Icons.school_outlined;
      case 'tienda':
        return Icons.storefront_outlined;
      case 'cancha':
        return Icons.park_outlined;
      case 'desvio':
        return Icons.alt_route;
      default:
        return Icons.place_outlined;
    }
  }

  Future<void> _pickNearestByGps() async {
    if (widget.landmarks.isEmpty) return;
    setState(() => _locating = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Activa el GPS de tu teléfono.')),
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
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Permiso de ubicación necesario para detectar tu punto cercano.'),
            ),
          );
        }
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 8),
        ),
      );
      final userPoint = LatLng(pos.latitude, pos.longitude);
      const distCalc = Distance();

      RuralLandmark nearest = widget.landmarks.first;
      double minMeters = double.infinity;
      for (final lm in widget.landmarks) {
        final d = distCalc.as(
          LengthUnit.Meter,
          userPoint,
          LatLng(lm.lat, lm.lng),
        );
        if (d < minMeters) {
          minMeters = d;
          nearest = lm;
        }
      }

      if (mounted) Navigator.pop(context, nearest);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo obtener GPS: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = widget.landmarks.where((lm) {
      if (_selectedCanton != null && lm.cantonName != _selectedCanton) {
        return false;
      }
      if (query.isEmpty) return true;
      return lm.name.toLowerCase().contains(query) ||
          lm.communityName.toLowerCase().contains(query) ||
          lm.cantonName.toLowerCase().contains(query) ||
          lm.category.toLowerCase().contains(query);
    }).toList();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (ctx, scrollCtrl) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  widget.title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Buscar iglesia, escuela, comunidad o cantón...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _locating ? null : _pickNearestByGps,
                icon: _locating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.my_location),
                label: const Text('Elegir punto de referencia más cercano (GPS)'),
              ),
            ),
          ),
          if (widget.cantons.isNotEmpty)
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: const Text('Todos los cantones'),
                      selected: _selectedCanton == null,
                      onSelected: (_) => setState(() => _selectedCanton = null),
                    ),
                  ),
                  ...widget.cantons.map(
                    (c) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(c),
                        selected: _selectedCanton == c,
                        onSelected: (_) => setState(() => _selectedCanton = c),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: filtered.isEmpty
                ? const Center(
                    child: Text('No se encontraron puntos de referencia.'),
                  )
                : ListView.separated(
                    controller: scrollCtrl,
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final lm = filtered[i];
                      final isSelected = lm.id == widget.selectedId;
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: isSelected
                              ? const Color(0xFF10B981)
                              : Colors.grey.shade200,
                          child: Icon(
                            _categoryIcon(lm.category),
                            color: isSelected ? Colors.white : Colors.black87,
                            size: 20,
                          ),
                        ),
                        title: Text(
                          lm.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text('${lm.communityName} • ${lm.cantonName}'),
                        trailing: isSelected
                            ? const Icon(
                                Icons.check_circle,
                                color: Color(0xFF10B981),
                              )
                            : null,
                        onTap: () => Navigator.pop(ctx, lm),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
