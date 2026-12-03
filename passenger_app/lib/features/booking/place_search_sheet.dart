import 'dart:async';
import 'package:flutter/material.dart';

import '../../core/geocoding_service.dart';

class PlacePickerResult {
  final PlacePoint? place;
  final bool useCurrentGps;
  final bool pickOnMap;

  const PlacePickerResult({
    this.place,
    this.useCurrentGps = false,
    this.pickOnMap = false,
  });
}

class PlaceSearchSheet extends StatefulWidget {
  final String title;
  final bool allowCurrentGps;

  const PlaceSearchSheet({
    super.key,
    required this.title,
    this.allowCurrentGps = true,
  });

  static Future<PlacePickerResult?> show(
    BuildContext context, {
    required String title,
    bool allowCurrentGps = true,
  }) {
    return showModalBottomSheet<PlacePickerResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PlaceSearchSheet(
        title: title,
        allowCurrentGps: allowCurrentGps,
      ),
    );
  }

  @override
  State<PlaceSearchSheet> createState() => _PlaceSearchSheetState();
}

class _PlaceSearchSheetState extends State<PlaceSearchSheet> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<PlacePoint> _results = [];
  bool _searching = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    if (value.trim().length < 3) {
      setState(() {
        _results = [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 450), () async {
      final found = await GeocodingService.searchPlaces(value);
      if (!mounted) return;
      setState(() {
        _results = found;
        _searching = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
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
              autofocus: true,
              onChanged: _onQueryChanged,
              decoration: InputDecoration(
                hintText: 'Ej. Parque Guzmán, Cantón Hato Nuevo, Hospital...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : (_searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _searchCtrl.clear();
                                _onQueryChanged('');
                              },
                            )
                          : null),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.allowCurrentGps)
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pop(
                      ctx,
                      const PlacePickerResult(useCurrentGps: true),
                    ),
                    icon: const Icon(Icons.my_location, color: Color(0xFF10B981)),
                    label: const Text('Usar mi ubicación actual (GPS)'),
                  ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: () => Navigator.pop(
                    ctx,
                    const PlacePickerResult(pickOnMap: true),
                  ),
                  icon: const Icon(Icons.touch_app_outlined),
                  label: const Text('Seleccionar tocando directamente en el mapa'),
                ),
              ],
            ),
          ),
          const Divider(height: 16),
          Expanded(
            child: _results.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _searchCtrl.text.trim().length < 3
                            ? 'Escribe al menos 3 letras para buscar cualquier dirección o lugar en El Salvador, o toca un botón arriba.'
                            : (_searching
                                  ? 'Buscando direcciones...'
                                  : 'No se encontraron resultados. Prueba seleccionar tocando el mapa.'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.black54),
                      ),
                    ),
                  )
                : ListView.separated(
                    controller: scrollCtrl,
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final place = _results[i];
                      return ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: Color(0xFFE2E8F0),
                          child: Icon(Icons.place, color: Color(0xFF0F172A)),
                        ),
                        title: Text(
                          place.address,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${place.lat.toStringAsFixed(5)}, ${place.lng.toStringAsFixed(5)}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        onTap: () => Navigator.pop(
                          ctx,
                          PlacePickerResult(place: place),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
