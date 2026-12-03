class RuralLandmark {
  final int id;
  final String name;
  final String category;
  final String communityName;
  final String cantonName;
  final double lat;
  final double lng;

  const RuralLandmark({
    required this.id,
    required this.name,
    required this.category,
    required this.communityName,
    required this.cantonName,
    required this.lat,
    required this.lng,
  });

  String get displayLabel => '$name — $communityName ($cantonName)';
}

class MunicipalRateModel {
  final String vehicleType;
  final double baseFare;
  final double pricePerKm;
  final double ruralSurcharge;

  const MunicipalRateModel({
    required this.vehicleType,
    required this.baseFare,
    required this.pricePerKm,
    required this.ruralSurcharge,
  });

  factory MunicipalRateModel.fromJson(Map<String, dynamic> json) {
    return MunicipalRateModel(
      vehicleType: json['vehicle_type'].toString(),
      baseFare: (json['base_fare'] as num).toDouble(),
      pricePerKm: (json['price_per_km'] as num).toDouble(),
      ruralSurcharge: (json['rural_surcharge'] as num).toDouble(),
    );
  }
}

class OfflineCatalogData {
  final int municipalityId;
  final String municipalityName;
  final List<MunicipalRateModel> rates;
  final List<RuralLandmark> landmarks;
  final List<String> cantons;

  const OfflineCatalogData({
    required this.municipalityId,
    required this.municipalityName,
    required this.rates,
    required this.landmarks,
    required this.cantons,
  });

  factory OfflineCatalogData.fromJson(Map<String, dynamic> data) {
    final muni = data['municipality'] as Map<String, dynamic>?;
    final muniId = muni?['id'] as int? ?? 1;
    final muniName = muni?['name']?.toString() ?? 'San Miguel';

    final rates = ((data['rates'] as List<dynamic>?) ?? [])
        .map((r) => MunicipalRateModel.fromJson(r as Map<String, dynamic>))
        .toList();

    final landmarks = <RuralLandmark>[];
    final cantonNames = <String>[];

    for (final canton in (data['cantons'] ?? [])) {
      final cName = canton['name'].toString();
      cantonNames.add(cName);
      for (final comm in (canton['communities'] ?? [])) {
        final comName = comm['name'].toString();
        for (final lm in (comm['landmarks'] ?? [])) {
          landmarks.add(
            RuralLandmark(
              id: lm['id'] as int,
              name: lm['name'].toString(),
              category: lm['category']?.toString() ?? 'otro',
              communityName: comName,
              cantonName: cName,
              lat: (lm['lat'] as num).toDouble(),
              lng: (lm['lng'] as num).toDouble(),
            ),
          );
        }
      }
    }

    return OfflineCatalogData(
      municipalityId: muniId,
      municipalityName: muniName,
      rates: rates,
      landmarks: landmarks,
      cantons: cantonNames,
    );
  }
}
