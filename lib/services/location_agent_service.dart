import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Um lugar encontrado à volta do utilizador (OpenStreetMap/Overpass).
class NearbyPlace {
  final String name;
  final String category;
  final double distanceM;
  final String address;
  final double lat;
  final double lng;

  const NearbyPlace({
    required this.name,
    required this.category,
    required this.distanceM,
    required this.address,
    required this.lat,
    required this.lng,
  });
}

/// Serviço de localização da Fase 2:
/// - posição exata/tempo real
/// - morada aproximada (reverse-geocode)
/// - lugares reais à volta via Overpass (gratuito, sem chave)
/// - monitor de deslocamento em km (começa/para por voz, acumulado por dia)
class LocationAgentService {
  LocationAgentService._();
  static final LocationAgentService instance = LocationAgentService._();

  static const int _minDistanceM = 8;
  static const int _maxNearby = 10;
  static const List<String> _overpassEndpoints = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
  ];

  bool _tracking = false;
  StreamSubscription<Position>? _trackSub;
  Position? _lastTrackPoint;

  bool get isTracking => _tracking;

  // ── Permissões ──────────────────────────────────────────────────────

  Future<bool> hasLocationPermission() async {
    if (!await Permission.locationWhenInUse.isGranted) return false;
    return Geolocator.isLocationServiceEnabled();
  }

  Future<bool> requestLocationPermission() async {
    final status = await Permission.locationWhenInUse.request();
    if (!status.isGranted) {
      if (await Permission.location.isPermanentlyDenied) {
        await openAppSettings();
      }
      return false;
    }
    return Geolocator.isLocationServiceEnabled();
  }

  // ── Posição ─────────────────────────────────────────────────────────

  Future<Position?> currentPosition() async {
    if (!await hasLocationPermission()) return null;
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<String> reverseAddress(double lat, double lng) async {
    try {
      final places = await placemarkFromCoordinates(lat, lng);
      if (places.isEmpty) return '';
      final p = places.first;
      final parts = <String>[
        if (p.street != null && p.street!.isNotEmpty) p.street!,
        if (p.subLocality != null && p.subLocality!.isNotEmpty) p.subLocality!,
        if (p.locality != null && p.locality!.isNotEmpty) p.locality!,
        if (p.country != null && p.country!.isNotEmpty) p.country!,
      ];
      return parts.take(3).join(', ');
    } catch (_) {
      return '';
    }
  }

  /// Resumo simples para a ação get_location.
  Future<String> getLocationSummary() async {
    final pos = await currentPosition();
    if (pos == null) {
      return 'Não foi possível obter a localização. Verifica se a permissão de '
          'localização e o GPS estão ativos.';
    }
    final addr = await reverseAddress(pos.latitude, pos.longitude);
    final km = await dailyDistanceKm();
    final sb = StringBuffer()
      ..writeln(
          'Localização atual: lat ${pos.latitude.toStringAsFixed(6)}, '
          'lng ${pos.longitude.toStringAsFixed(6)}')
      ..writeln('Precisão: ±${pos.accuracy.toStringAsFixed(0)} m');
    if (addr.isNotEmpty) sb.writeln('Morada aproximada: $addr');
    if (pos.speed > 0) {
      sb.writeln('Velocidade atual: ${(pos.speed * 3.6).toStringAsFixed(1)} km/h');
    }
    sb.writeln('Deslocamento monitorizado hoje: ${km.toStringAsFixed(2)} km');
    return sb.toString();
  }

  // ── Lugares à volta (Overpass/OpenStreetMap) ─────────────────────────

  static const Map<String, String> _amenityByKeyword = {
    'restaurante': 'restaurant',
    'restaurant': 'restaurant',
    'pizza': 'restaurant',
    'comer': 'restaurant',
    'café': 'cafe',
    'cafe': 'cafe',
    'farmácia': 'pharmacy',
    'farmacia': 'pharmacy',
    'supermercado': 'supermarket',
    'supermarket': 'supermarket',
    'mercado': 'supermarket',
    'padaria': 'bakery',
    'pão': 'bakery',
    'caixa': 'atm',
    'atm': 'atm',
    'multibanco': 'atm',
    'banco': 'bank',
    'gasolina': 'fuel',
    'gasolinera': 'fuel',
    'combustível': 'fuel',
    'combustivel': 'fuel',
    'posto': 'fuel',
    'hospital': 'hospital',
    'urgência': 'hospital',
    'hotel': 'hotel',
    'alojamento': 'hotel',
    'clínica': 'clinic',
    'clinica': 'clinic',
    'ginásio': 'gym',
    'ginasio': 'gym',
    'bar': 'bar',
  };

  /// Adivinha a categoria amenity a partir da pergunta.
  String inferCategory(String query) {
    final q = query.toLowerCase();
    for (final entry in _amenityByKeyword.entries) {
      if (q.contains(entry.key)) return entry.value;
    }
    return 'restaurant';
  }

  /// Busca lugares reais à volta da posição atual via OpenStreetMap.
  Future<List<NearbyPlace>> nearby({
    String category = 'restaurant',
    int radiusM = 1500,
  }) async {
    final pos = await currentPosition();
    if (pos == null) return [];
    final sanitized = category.trim().toLowerCase().replaceAll(' ', '_');
    if (sanitized.isEmpty) return [];

    final query = '''
[out:json][timeout:25];
(
  node["amenity"="$sanitized"](around:$radiusM,${pos.latitude},${pos.longitude});
  way["amenity"="$sanitized"](around:$radiusM,${pos.latitude},${pos.longitude});
);
out center ${_maxNearby + 10};
''';

    for (final endpoint in _overpassEndpoints) {
      try {
        final response = await http
            .post(Uri.parse(endpoint), body: {'data': query})
            .timeout(const Duration(seconds: 25));
        if (response.statusCode != 200) continue;
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final elements = data['elements'] as List<dynamic>? ?? [];
        final places = <NearbyPlace>[];

        for (final el in elements) {
          if (el is! Map<String, dynamic>) continue;
          final tags = el['tags'] as Map<String, dynamic>? ?? {};
          final name = tags['name'] as String?;
          if (name == null || name.trim().isEmpty) continue;
          double lat;
          double lng;
          if (el['lat'] != null && el['lon'] != null) {
            lat = (el['lat'] as num).toDouble();
            lng = (el['lon'] as num).toDouble();
          } else {
            final center = el['center'] as Map<String, dynamic>?;
            if (center == null) continue;
            lat = (center['lat'] as num).toDouble();
            lng = (center['lon'] as num).toDouble();
          }
          final dist = _haversineM(pos.latitude, pos.longitude, lat, lng);
          places.add(NearbyPlace(
            name: name,
            category: sanitized,
            distanceM: dist,
            address: tags['addr:street'] as String? ?? '',
            lat: lat,
            lng: lng,
          ));
        }

        places.sort((a, b) => a.distanceM.compareTo(b.distanceM));
        return places.take(_maxNearby).toList();
      } catch (_) {
        // tenta o próximo endpoint
      }
    }
    return [];
  }

  /// Formata a lista de lugares para a IA analisar.
  String formatNearbyList(List<NearbyPlace> places) {
    if (places.isEmpty) return '';
    final sb = StringBuffer('Lugares encontrados à volta (OpenStreetMap, '
        'ordenados por distância):\n');
    for (final p in places) {
      final d = p.distanceM < 1000
          ? '${p.distanceM.toStringAsFixed(0)} m'
          : '${(p.distanceM / 1000).toStringAsFixed(1)} km';
      sb.writeln(
          '- ${p.name} | ${_categoryLabel(p.category)} | a $d de ti'
          '${p.address.isNotEmpty ? ' | ${p.address}' : ''}');
    }
    return sb.toString();
  }

  String _categoryLabel(String category) {
    switch (category) {
      case 'restaurant':
        return 'restaurante';
      case 'cafe':
        return 'café';
      case 'pharmacy':
        return 'farmácia';
      case 'supermarket':
        return 'supermercado';
      case 'bakery':
        return 'padaria';
      case 'atm':
        return 'multibanco';
      case 'bank':
        return 'banco';
      case 'fuel':
        return 'bomba de combustível';
      case 'hospital':
        return 'hospital';
      case 'clinic':
        return 'clínica';
      case 'gym':
        return 'ginásio';
      case 'hotel':
        return 'hotel';
      default:
        return category;
    }
  }

  // ── Contexto híbrido para a IA ───────────────────────────────────────

  static const List<String> _locationKeywords = [
    'perto de mim',
    'mais perto',
    'mais próximo',
    'mais proximo',
    'aqui perto',
    'à minha volta',
    'a minha volta',
    'onde estou',
    'minha localização',
    'minha localizacao',
    'restaurante',
    'café',
    'cafezinho',
    'supermercado',
    'farmácia',
    'farmacia',
    'padaria',
    'multibanco',
    'banco',
    'gasolina',
    'bomba',
    'hospital',
    'hotel',
    'larer',
    'comida',
    'comer',
    'jantar',
    'almoçar',
    'lanchar',
    'morada',
    'endereço',
    'endereco',
    'km',
    'quilómetros',
    'quilômetros',
    'quilometros',
    'deslocamento',
  ];

  /// Monta o bloco de contexto a injetar no pedido da IA (híbrido).
  Future<String> buildLocationContext(String query) async {
    final pos = await currentPosition();
    if (pos == null) return '';

    final buf = StringBuffer();
    buf.writeln('LOCALIZAÇÃO DO TELEMÓVEL (tempo real):');
    buf.writeln('coord=${pos.latitude.toStringAsFixed(6)},'
        '${pos.longitude.toStringAsFixed(6)} precisão=±${pos.accuracy.toStringAsFixed(0)}m');
    final addr = await reverseAddress(pos.latitude, pos.longitude);
    if (addr.isNotEmpty) buf.writeln('morada aproximada: $addr');
    if (pos.speed > 0) {
      buf.writeln('velocidade atual: ${(pos.speed * 3.6).toStringAsFixed(1)} km/h');
    }

    final km = await dailyDistanceKm();
    if (_tracking || km > 0) {
      buf.writeln('deslocamento monitorizado hoje: ${km.toStringAsFixed(2)} km');
    }

    if (_isLocationQuery(query)) {
      final category = inferCategory(query);
      final places = await nearby(category: category, radiusM: 1500);
      final list = formatNearbyList(places);
      if (list.isNotEmpty) buf.writeln('\n$list');
    }
    return buf.toString();
  }

  bool _isLocationQuery(String query) {
    final q = query.toLowerCase();
    return _locationKeywords.any(q.contains);
  }

  // ── Monitor de deslocamento (km) ─────────────────────────────────────

  /// Liga o monitor: acumula deslocamento por Haverína enquanto a app corre.
  Future<String> startTracking() async {
    if (_tracking) {
      return 'A monitorização de deslocamento já está ligada.';
    }
    if (!await hasLocationPermission()) {
      final ok = await requestLocationPermission();
      if (!ok) {
        return 'Não foi possível ligar a monitorização: falta permissão de '
            'localização e/ou GPS ativo.';
      }
    }
    _lastTrackPoint = null;
    try {
      _trackSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: _minDistanceM,
        ),
      ).listen((p) => _onTrackPoint(p));
      _tracking = true;
    } catch (_) {
      return 'Não foi possível iniciar a monitorização.';
    }
    return 'Monitorização de deslocamento ligada. Vou acumular os quilómetros '
        'percorridos. Para parares, diz “para a monitorização”.';
  }

  void _onTrackPoint(Position p) {
    final prev = _lastTrackPoint;
    _lastTrackPoint = p;
    if (prev == null) return;
    final d = _haversineM(prev.latitude, prev.longitude, p.latitude, p.longitude);
    if (d < _minDistanceM) return;
    _addDistanceToToday(d / 1000.0);
  }

  /// Desliga o monitor e devolve o total para a IA responder.
  Future<String> stopTracking() async {
    await _trackSub?.cancel();
    _trackSub = null;
    _tracking = false;
    final km = await dailyDistanceKm();
    return 'Monitorização desligada. Deslocamento acumulado hoje: '
        '${km.toStringAsFixed(2)} km.';
  }

  Future<double> dailyDistanceKm() async {
    final prefs = await SharedPreferences.getInstance();
    final key = _dayKey();
    return prefs.getDouble(key) ?? 0.0;
  }

  Future<void> _addDistanceToToday(double km) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _dayKey();
    final current = prefs.getDouble(key) ?? 0.0;
    await prefs.setDouble(key, current + km);
  }

  Future<int> resetToday() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_dayKey());
    return 0;
  }

  String _dayKey() {
    final now = DateTime.now();
    return 'location_km_${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  double _haversineM(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0; // raio da Terra em metros
    final dLat = _rad(lat2 - lat1);
    final dLng = _rad(lng2 - lng1);
    final a = math.pow(math.sin(dLat / 2), 2) +
        math.cos(_rad(lat1)) * math.cos(_rad(lat2)) * math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.sqrt(a));
  }

  double _rad(double deg) => deg * math.pi / 180.0;

  void dispose() {
    _trackSub?.cancel();
    _tracking = false;
  }
}