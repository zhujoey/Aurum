import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Google Places API (New) key. Supply at build/run time:
///   flutter run --dart-define=PLACES_API_KEY=your_key
/// When empty, discovery falls back to OpenStreetMap only.
const String kPlacesApiKey = String.fromEnvironment('PLACES_API_KEY');

enum PlaceCategory { club, venue, outdoor }

enum PlaceSource { google, osm }

/// A table tennis venue discovered from an online source.
class NearbyPlace {
  final String id;
  final String name;
  final double lat;
  final double lng;
  final PlaceCategory category;
  final PlaceSource source;
  final String? typeLabel;
  final String? address;
  final double? rating;
  final int? ratingCount;
  final bool? openNow;
  final String? phone;
  final String? website;
  final String? summary;
  final List<String> hours;
  final String? mapsUrl;
  final bool? free;
  int tables;

  NearbyPlace({
    required this.id,
    required this.name,
    required this.lat,
    required this.lng,
    required this.category,
    required this.source,
    this.typeLabel,
    this.address,
    this.rating,
    this.ratingCount,
    this.openNow,
    this.phone,
    this.website,
    this.summary,
    this.hours = const [],
    this.mapsUrl,
    this.free,
    this.tables = 0,
  });

  bool get indoor => category != PlaceCategory.outdoor;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'lat': lat,
        'lng': lng,
        'category': category.name,
        'source': source.name,
        'typeLabel': typeLabel,
        'address': address,
        'rating': rating,
        'ratingCount': ratingCount,
        'openNow': openNow,
        'phone': phone,
        'website': website,
        'summary': summary,
        'hours': hours,
        'mapsUrl': mapsUrl,
        'free': free,
        'tables': tables,
      };

  factory NearbyPlace.fromJson(Map<String, dynamic> j) => NearbyPlace(
        id: j['id'] as String,
        name: j['name'] as String,
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
        category: PlaceCategory.values.byName(j['category'] as String),
        source: PlaceSource.values.byName(j['source'] as String),
        typeLabel: j['typeLabel'] as String?,
        address: j['address'] as String?,
        rating: (j['rating'] as num?)?.toDouble(),
        ratingCount: (j['ratingCount'] as num?)?.toInt(),
        // Open/closed goes stale quickly, so don't trust a cached value.
        openNow: null,
        phone: j['phone'] as String?,
        website: j['website'] as String?,
        summary: j['summary'] as String?,
        hours: ((j['hours'] as List?) ?? []).cast<String>(),
        mapsUrl: j['mapsUrl'] as String?,
        free: j['free'] as bool?,
        tables: (j['tables'] as num?)?.toInt() ?? 0,
      );
}

class DiscoveryResult {
  final List<NearbyPlace> places;
  final bool usedGoogle;
  final List<String> errors;
  final DateTime fetchedAt;
  DiscoveryResult(this.places, this.usedGoogle, this.errors, {DateTime? fetchedAt})
      : fetchedAt = fetchedAt ?? DateTime.now();
}

class PlacesDiscoveryService {
  static bool get hasGoogleKey => kPlacesApiKey.isNotEmpty;

  /// Searches Google (if configured) and OpenStreetMap in parallel, then merges.
  static Future<DiscoveryResult> search(double lat, double lng, {double radiusKm = 15}) async {
    final errors = <String>[];

    Future<List<NearbyPlace>> safe(Future<List<NearbyPlace>> Function() f, String label) async {
      try {
        return await f();
      } catch (e) {
        debugPrint('Places discovery ($label) failed: $e');
        errors.add(label);
        return [];
      }
    }

    final results = await Future.wait([
      if (hasGoogleKey) safe(() => _searchGoogle(lat, lng, radiusKm), 'Google') else Future.value(<NearbyPlace>[]),
      safe(() => _searchOsm(lat, lng, radiusKm), 'OpenStreetMap'),
    ]);

    final result =
        DiscoveryResult(_merge(results[0], results[1]), hasGoogleKey && !errors.contains('Google'), errors);

    // Only cache successful lookups so a network blip doesn't stick around.
    if (errors.isEmpty) {
      unawaited(_saveCache(lat, lng, radiusKm, result));
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Local cache (OpenStreetMap can take ~50 s; Google costs money per call)
  // ---------------------------------------------------------------------------

  static const _cacheKey = 'places_discovery_cache_v1';

  /// Returns the cached result if it was fetched within [maxAge] for roughly
  /// the same spot (< 1.5 km away) and the same search radius.
  static Future<DiscoveryResult?> cached(double lat, double lng, double radiusKm,
      {Duration maxAge = const Duration(hours: 24)}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null) return null;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final fetchedAt = DateTime.fromMillisecondsSinceEpoch(j['ts'] as int);
      if (DateTime.now().difference(fetchedAt) > maxAge) return null;
      if ((j['radius'] as num).toDouble() != radiusKm) return null;
      if (distanceMeters(lat, lng, (j['lat'] as num).toDouble(), (j['lng'] as num).toDouble()) > 1500) {
        return null;
      }
      final places = ((j['places'] as List?) ?? [])
          .map((e) => NearbyPlace.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
      return DiscoveryResult(places, j['usedGoogle'] == true, const [], fetchedAt: fetchedAt);
    } catch (e) {
      debugPrint('Places cache read failed: $e');
      return null;
    }
  }

  static Future<void> _saveCache(double lat, double lng, double radiusKm, DiscoveryResult r) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _cacheKey,
        jsonEncode({
          'ts': r.fetchedAt.millisecondsSinceEpoch,
          'lat': lat,
          'lng': lng,
          'radius': radiusKm,
          'usedGoogle': r.usedGoogle,
          'places': r.places.map((p) => p.toJson()).toList(),
        }),
      );
    } catch (e) {
      debugPrint('Places cache write failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Google Places API (New) – Text Search
  // ---------------------------------------------------------------------------

  static const _googleFields = [
    'places.id',
    'places.displayName',
    'places.shortFormattedAddress',
    'places.location',
    'places.rating',
    'places.userRatingCount',
    'places.primaryTypeDisplayName',
    'places.types',
    'places.currentOpeningHours.openNow',
    'places.regularOpeningHours.weekdayDescriptions',
    'places.nationalPhoneNumber',
    'places.websiteUri',
    'places.editorialSummary',
    'places.googleMapsUri',
  ];

  static Future<List<NearbyPlace>> _searchGoogle(double lat, double lng, double radiusKm) async {
    const queries = ['table tennis', 'ping pong'];
    final responses = await Future.wait(queries.map((q) => _googleQuery(q, lat, lng, radiusKm)));

    final byId = <String, NearbyPlace>{};
    for (final list in responses) {
      for (final p in list) {
        byId.putIfAbsent(p.id, () => p);
      }
    }
    return byId.values.toList();
  }

  static Future<List<NearbyPlace>> _googleQuery(String query, double lat, double lng, double radiusKm) async {
    final res = await http
        .post(
          Uri.parse('https://places.googleapis.com/v1/places:searchText'),
          headers: {
            'Content-Type': 'application/json',
            'X-Goog-Api-Key': kPlacesApiKey,
            'X-Goog-FieldMask': _googleFields.join(','),
          },
          body: jsonEncode({
            'textQuery': query,
            'pageSize': 20,
            'locationBias': {
              'circle': {
                'center': {'latitude': lat, 'longitude': lng},
                'radius': min(radiusKm * 1000, 50000.0),
              },
            },
          }),
        )
        .timeout(const Duration(seconds: 12));

    if (res.statusCode != 200) {
      throw Exception('Google Places HTTP ${res.statusCode}: ${res.body}');
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final places = (data['places'] as List?) ?? [];
    return places.map((raw) {
      final p = raw as Map<String, dynamic>;
      final name = (p['displayName']?['text'] ?? 'Unknown').toString();
      final typeLabel = p['primaryTypeDisplayName']?['text']?.toString();
      final types = ((p['types'] as List?) ?? []).map((e) => e.toString()).toList();
      final haystack = '$name ${typeLabel ?? ''}'.toLowerCase();

      PlaceCategory category;
      if (haystack.contains('table tennis') || haystack.contains('ping pong') || haystack.contains('ping-pong')) {
        category = PlaceCategory.club;
      } else if (types.contains('park')) {
        category = PlaceCategory.outdoor;
      } else {
        category = PlaceCategory.venue;
      }

      return NearbyPlace(
        id: 'g:${p['id']}',
        name: name,
        lat: (p['location']?['latitude'] as num?)?.toDouble() ?? lat,
        lng: (p['location']?['longitude'] as num?)?.toDouble() ?? lng,
        category: category,
        source: PlaceSource.google,
        typeLabel: typeLabel,
        address: p['shortFormattedAddress']?.toString(),
        rating: (p['rating'] as num?)?.toDouble(),
        ratingCount: (p['userRatingCount'] as num?)?.toInt(),
        openNow: p['currentOpeningHours']?['openNow'] as bool?,
        phone: p['nationalPhoneNumber']?.toString(),
        website: p['websiteUri']?.toString(),
        summary: p['editorialSummary']?['text']?.toString(),
        hours: ((p['regularOpeningHours']?['weekdayDescriptions'] as List?) ?? [])
            .map((e) => e.toString())
            .toList(),
        mapsUrl: p['googleMapsUri']?.toString(),
      );
    }).toList();
  }

  // ---------------------------------------------------------------------------
  // OpenStreetMap – Overpass API (free, no key)
  // ---------------------------------------------------------------------------

  static const _overpassEndpoints = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
  ];

  static Future<List<NearbyPlace>> _searchOsm(double lat, double lng, double radiusKm) async {
    final r = (radiusKm * 1000).round();
    final query = '''
[out:json][timeout:40];
nwr["sport"~"(^|;)table_tennis(\$|;)"](around:$r,$lat,$lng);
out center tags;
''';
    // Overpass rejects generic clients (HTTP 406) without an identifying User-Agent.
    // Browsers forbid setting User-Agent, and send their own anyway.
    final headers = {
      'Accept': 'application/json',
      if (!kIsWeb) 'User-Agent': 'Aurum/1.0 (table tennis spot finder)',
    };

    http.Response? res;
    Object? lastError;
    for (final endpoint in _overpassEndpoints) {
      try {
        res = await http
            .post(Uri.parse(endpoint), headers: headers, body: {'data': query})
            .timeout(const Duration(seconds: 45));
        if (res.statusCode == 200) break;
        lastError = 'HTTP ${res.statusCode}';
      } catch (e) {
        lastError = e;
      }
      res = null;
    }
    if (res == null) throw Exception('Overpass failed: $lastError');

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final elements = (data['elements'] as List?) ?? [];
    final out = <NearbyPlace>[];

    for (final raw in elements) {
      final e = raw as Map<String, dynamic>;
      final tags = (e['tags'] as Map?)?.cast<String, dynamic>() ?? {};
      final eLat = (e['lat'] ?? e['center']?['lat']) as num?;
      final eLng = (e['lon'] ?? e['center']?['lon']) as num?;
      if (eLat == null || eLng == null) continue;

      final leisure = tags['leisure']?.toString();
      final isPitch = leisure == 'pitch' || leisure == 'park';
      final isIndoor = tags['indoor'] == 'yes' || tags['covered'] == 'yes' || tags['building'] != null;
      final name = tags['name']?.toString();

      PlaceCategory category;
      if (isPitch && !isIndoor) {
        category = PlaceCategory.outdoor;
      } else if (tags['club'] == 'sport' || leisure == 'sports_centre' || leisure == 'sports_hall') {
        category = PlaceCategory.club;
      } else {
        category = PlaceCategory.venue;
      }

      final street = [tags['addr:housenumber'], tags['addr:street']].whereType<String>().join(' ');
      final city = tags['addr:city']?.toString();
      final address = [if (street.isNotEmpty) street, ?city].join(', ');

      final fee = tags['fee']?.toString();
      out.add(NearbyPlace(
        id: 'o:${e['type']}/${e['id']}',
        name: name ?? (category == PlaceCategory.outdoor ? 'Outdoor ping pong table' : 'Table tennis venue'),
        lat: eLat.toDouble(),
        lng: eLng.toDouble(),
        category: category,
        source: PlaceSource.osm,
        typeLabel: category == PlaceCategory.outdoor ? 'Public table' : null,
        address: address.isEmpty ? null : address,
        phone: (tags['phone'] ?? tags['contact:phone'])?.toString(),
        website: (tags['website'] ?? tags['contact:website'])?.toString(),
        hours: tags['opening_hours'] != null ? [tags['opening_hours'].toString()] : const [],
        free: fee == 'no' ? true : (fee == 'yes' ? false : (category == PlaceCategory.outdoor ? true : null)),
        tables: 1,
      ));
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // Merge / dedupe
  // ---------------------------------------------------------------------------

  static List<NearbyPlace> _merge(List<NearbyPlace> google, List<NearbyPlace> osm) {
    final merged = <NearbyPlace>[...google];

    for (final o in osm) {
      // Google already has this venue -> skip the OSM copy.
      if (google.any((g) => distanceMeters(g.lat, g.lng, o.lat, o.lng) < 100)) continue;

      // Same venue mapped twice in OSM (e.g. as a building and as a point).
      if (o.source == PlaceSource.osm &&
          o.category != PlaceCategory.outdoor &&
          merged.any((m) =>
              m.name.toLowerCase() == o.name.toLowerCase() &&
              distanceMeters(m.lat, m.lng, o.lat, o.lng) < 300)) {
        continue;
      }

      // Several unnamed outdoor tables in the same spot -> one entry with a table count.
      if (o.category == PlaceCategory.outdoor) {
        final cluster = merged.where((m) =>
            m.source == PlaceSource.osm &&
            m.category == PlaceCategory.outdoor &&
            distanceMeters(m.lat, m.lng, o.lat, o.lng) < 60);
        if (cluster.isNotEmpty) {
          cluster.first.tables += 1;
          continue;
        }
      }
      merged.add(o);
    }
    return merged;
  }

  static double distanceMeters(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180;
    final dLng = (lng2 - lng1) * pi / 180;
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180) * cos(lat2 * pi / 180) * sin(dLng / 2) * sin(dLng / 2);
    return 2 * r * asin(sqrt(a));
  }
}
