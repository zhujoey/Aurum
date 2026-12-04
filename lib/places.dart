import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:aurum/auth_service.dart';
import 'package:aurum/language_service.dart';
import 'package:aurum/places_discovery.dart';
import 'package:aurum/ui_helpers.dart';

/// Firestore collection holding user-recorded table tennis spots.
const String kPlacesCollection = 'tt_places';

const double _kmPerMile = 1.609344;

// ============================================================================
// Models
// ============================================================================

/// A table tennis spot recorded by a player via GPS.
class TTPlace {
  final String id;
  final String name;
  final String notes;
  final double lat;
  final double lng;
  final bool indoor;
  final bool free;
  final int tables;
  final String addedBy;
  final String addedByName;
  final Map<String, int> ratings;

  TTPlace({
    required this.id,
    required this.name,
    required this.notes,
    required this.lat,
    required this.lng,
    required this.indoor,
    required this.free,
    required this.tables,
    required this.addedBy,
    required this.addedByName,
    required this.ratings,
  });

  factory TTPlace.fromDoc(DocumentSnapshot doc) {
    final d = doc.data() as Map<String, dynamic>? ?? {};
    final rawRatings = (d['ratings'] as Map<String, dynamic>?) ?? {};
    return TTPlace(
      id: doc.id,
      name: (d['name'] ?? 'Unnamed spot').toString(),
      notes: (d['notes'] ?? '').toString(),
      lat: (d['lat'] as num?)?.toDouble() ?? 0,
      lng: (d['lng'] as num?)?.toDouble() ?? 0,
      indoor: d['indoor'] == true,
      free: d['free'] != false,
      tables: (d['tables'] as num?)?.toInt() ?? 1,
      addedBy: (d['addedBy'] ?? '').toString(),
      addedByName: (d['addedByName'] ?? '').toString(),
      ratings: rawRatings.map((k, v) => MapEntry(k, (v as num).toInt())),
    );
  }

  int get ratingCount => ratings.length;

  double get averageRating =>
      ratings.isEmpty ? 0 : ratings.values.reduce((a, b) => a + b) / ratings.length;

  /// Bayesian average so a single 5-star vote doesn't beat a well-reviewed spot.
  double get weightedRating {
    const prior = 3.0;
    const priorWeight = 2;
    final sum = ratings.values.fold<int>(0, (a, b) => a + b);
    return (sum + prior * priorWeight) / (ratings.length + priorWeight);
  }
}

/// A discovered venue or a player-recorded spot, scored for the current user.
class _Entry {
  final NearbyPlace? found;
  final TTPlace? spot;
  final double? km;
  final double? bearing;
  final double score;
  _Entry({this.found, this.spot, required this.km, required this.bearing, required this.score});

  double get lat => found?.lat ?? spot!.lat;
  double get lng => found?.lng ?? spot!.lng;
  String get name => found?.name ?? spot!.name;
  bool get indoor => found?.indoor ?? spot!.indoor;
  double? get miles => km == null ? null : km! / _kmPerMile;

  double? get rating {
    if (found != null) return (found!.ratingCount ?? 0) > 0 ? found!.rating : null;
    return spot!.ratingCount > 0 ? spot!.averageRating : null;
  }

  int get ratingCount => found?.ratingCount ?? spot!.ratingCount;
}

/// Visual identity for each kind of place.
class _Kind {
  final Color color;
  final Color deep;
  final IconData icon;
  final String label;
  const _Kind(this.color, this.deep, this.icon, this.label);

  static const club = _Kind(Color(0xFF14B8A6), Color(0xFF0F766E), Icons.sports_tennis, 'Table tennis club');
  static const venue = _Kind(Color(0xFF818CF8), Color(0xFF4338CA), Icons.groups_rounded, 'Community venue');
  static const outdoor = _Kind(Color(0xFF4ADE80), Color(0xFF15803D), Icons.park_rounded, 'Outdoor table');
  static const spot = _Kind(Color(0xFFC084FC), Color(0xFF7E22CE), Icons.person_pin_circle_rounded, 'Player spot');

  static _Kind of(_Entry e) {
    if (e.spot != null) return spot;
    return switch (e.found!.category) {
      PlaceCategory.club => club,
      PlaceCategory.venue => venue,
      PlaceCategory.outdoor => outdoor,
    };
  }
}

enum _PlaceFilter { all, indoor, outdoor, free, openNow }

enum _SortMode { recommended, nearest, topRated }

// ============================================================================
// Page
// ============================================================================

class PlacesPage extends StatefulWidget {
  const PlacesPage({super.key});

  @override
  State<PlacesPage> createState() => _PlacesPageState();
}

class _PlacesPageState extends State<PlacesPage> {
  static const Color _accent = Color(0xFF14B8A6);
  static const Color _gold = Color(0xFFFBBF24);
  static const List<double> _radiusOptionsMi = [3, 5, 10, 15, 30];
  static const _noticePrefKey = 'places_osm_notice_dismissed';

  final AuthService _authService = AuthService();
  final TextEditingController _searchController = TextEditingController();
  StreamSubscription<Position>? _positionSub;

  // Location
  Position? _position;
  String? _locationError;
  bool _serviceOff = false;
  bool _deniedForever = false;
  bool _locating = true;

  // Controls
  _PlaceFilter _filter = _PlaceFilter.all;
  _SortMode _sort = _SortMode.recommended;
  double _radiusMi = 10;
  String _query = '';
  bool _noticeDismissed = false;

  // Online discovery
  List<NearbyPlace> _discovered = [];
  bool _discovering = false;
  bool _hasDiscovered = false;
  bool _usedGoogle = false;
  List<String> _discoveryErrors = [];
  Position? _lastDiscoveryPos;
  DateTime? _fetchedAt;

  double get _radiusKm => _radiusMi * _kmPerMile;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      if (mounted) setState(() => _noticeDismissed = prefs.getBool(_noticePrefKey) ?? false);
    });
    _startTracking();
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // GPS & discovery
  // ---------------------------------------------------------------------------

  Future<String?> _ensurePermission() async {
    _serviceOff = false;
    _deniedForever = false;
    if (!await Geolocator.isLocationServiceEnabled()) {
      _serviceOff = true;
      return 'Location services are turned off.'.tr;
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied) {
      return 'Location permission denied.'.tr;
    }
    if (permission == LocationPermission.deniedForever) {
      _deniedForever = true;
      return 'Location permission permanently denied. Enable it in system settings.'.tr;
    }
    return null;
  }

  Future<void> _startTracking({bool forceDiscover = false}) async {
    setState(() {
      _locating = true;
      _locationError = null;
    });

    final error = await _ensurePermission();
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _locationError = error;
        _locating = false;
      });
      return;
    }

    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      if (!mounted) return;
      setState(() {
        _position = pos;
        _locating = false;
      });
      await _maybeDiscover(force: forceDiscover);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _locationError = 'Could not get your location.'.tr;
        _locating = false;
      });
    }

    _positionSub?.cancel();
    _positionSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 25),
    ).listen(
      (pos) {
        if (!mounted) return;
        setState(() => _position = pos);
        _maybeDiscover();
      },
      onError: (_) {},
    );
  }

  /// Shows cached results instantly, then refreshes from the network when the
  /// cache is stale, the user moved > ~1.2 mi, or a refresh was forced.
  Future<void> _maybeDiscover({bool force = false}) async {
    final pos = _position;
    if (pos == null || _discovering) return;

    final last = _lastDiscoveryPos;
    if (!force &&
        last != null &&
        Geolocator.distanceBetween(last.latitude, last.longitude, pos.latitude, pos.longitude) < 2000) {
      return;
    }

    if (!force) {
      final cached = await PlacesDiscoveryService.cached(pos.latitude, pos.longitude, _radiusKm);
      if (!mounted) return;
      if (cached != null) {
        _applyResult(cached, pos);
        if (DateTime.now().difference(cached.fetchedAt) < const Duration(hours: 6)) return;
      }
    }

    setState(() => _discovering = true);
    final result = await PlacesDiscoveryService.search(pos.latitude, pos.longitude, radiusKm: _radiusKm);
    if (!mounted) return;
    if (result.places.isEmpty && result.errors.isNotEmpty && _discovered.isNotEmpty) {
      setState(() {
        _discoveryErrors = result.errors;
        _discovering = false;
      });
      return;
    }
    _applyResult(result, pos);
    setState(() => _discovering = false);
  }

  void _applyResult(DiscoveryResult r, Position pos) {
    setState(() {
      _discovered = r.places;
      _usedGoogle = r.usedGoogle;
      _discoveryErrors = r.errors;
      _lastDiscoveryPos = pos;
      _fetchedAt = r.fetchedAt;
      _hasDiscovered = true;
    });
  }

  void _setRadius(double mi) {
    if (mi == _radiusMi || _discovering) return;
    UIHelpers.hapticTick();
    setState(() {
      _radiusMi = mi;
      _lastDiscoveryPos = null;
      _discovered = [];
      _hasDiscovered = false;
    });
    _maybeDiscover();
  }

  // ---------------------------------------------------------------------------
  // Scoring, filtering, sorting
  // ---------------------------------------------------------------------------

  /// Score = 50% proximity + 35% rating + 15% "how good a table tennis venue".
  double _score({required double? km, required double rating01, required double venue01}) {
    final proximity = km == null ? 0.5 : 1 / (1 + km / 3); // ~2 mi → 0.5
    return 0.50 * proximity + 0.35 * rating01 + 0.15 * venue01;
  }

  (double?, double?) _geo(double lat, double lng) {
    final pos = _position;
    if (pos == null) return (null, null);
    return (
      Geolocator.distanceBetween(pos.latitude, pos.longitude, lat, lng) / 1000,
      Geolocator.bearingBetween(pos.latitude, pos.longitude, lat, lng),
    );
  }

  _Entry _scoreFound(NearbyPlace p) {
    final (km, bearing) = _geo(p.lat, p.lng);
    double rating01 = 0.6;
    if (p.rating != null && (p.ratingCount ?? 0) > 0) {
      final n = p.ratingCount!;
      rating01 = ((p.rating! * n + 3.5 * 5) / (n + 5)) / 5;
    }
    final venue01 = switch (p.category) {
      PlaceCategory.club => 1.0,
      PlaceCategory.venue => 0.5,
      PlaceCategory.outdoor => 0.3 + 0.1 * min(p.tables, 4),
    };
    return _Entry(
        found: p, km: km, bearing: bearing, score: _score(km: km, rating01: rating01, venue01: venue01));
  }

  _Entry _scoreSpot(TTPlace p) {
    final (km, bearing) = _geo(p.lat, p.lng);
    return _Entry(
      spot: p,
      km: km,
      bearing: bearing,
      score: _score(km: km, rating01: p.weightedRating / 5, venue01: min(p.tables, 4) / 4),
    );
  }

  bool _passesFilter(_Entry e) {
    final f = e.found;
    switch (_filter) {
      case _PlaceFilter.all:
        return true;
      case _PlaceFilter.indoor:
        return e.indoor;
      case _PlaceFilter.outdoor:
        return !e.indoor;
      case _PlaceFilter.free:
        return f != null ? f.free == true : e.spot!.free;
      case _PlaceFilter.openNow:
        return f?.openNow == true;
    }
  }

  bool _matchesQuery(_Entry e) {
    if (_query.isEmpty) return true;
    final f = e.found;
    final haystack = [e.name, f?.address, f?.typeLabel, e.spot?.notes].whereType<String>().join(' ').toLowerCase();
    return haystack.contains(_query.toLowerCase());
  }

  void _sortEntries(List<_Entry> list) {
    int byDistance(_Entry a, _Entry b) => (a.km ?? double.infinity).compareTo(b.km ?? double.infinity);
    switch (_sort) {
      case _SortMode.recommended:
        list.sort((a, b) => b.score.compareTo(a.score));
      case _SortMode.nearest:
        list.sort(byDistance);
      case _SortMode.topRated:
        list.sort((a, b) {
          final r = (b.rating ?? -1).compareTo(a.rating ?? -1);
          if (r != 0) return r;
          final c = b.ratingCount.compareTo(a.ratingCount);
          return c != 0 ? c : byDistance(a, b);
        });
    }
  }

  List<String> _reasonsFor(_Entry e) {
    final reasons = <String>[];
    if (e.miles != null && e.miles! < 1) reasons.add('Very close'.tr);
    final f = e.found;
    if (f != null) {
      if (f.category == PlaceCategory.club) reasons.add('Dedicated venue'.tr);
      if ((f.rating ?? 0) >= 4.5 && (f.ratingCount ?? 0) >= 10) reasons.add('Highly rated'.tr);
      if (f.openNow == true) reasons.add('Open now'.tr);
      if (f.free == true) reasons.add('Free'.tr);
      if (f.tables > 1) reasons.add('${f.tables} ${"tables".tr}');
    } else {
      final s = e.spot!;
      if (s.ratingCount >= 2 && s.averageRating >= 4.0) reasons.add('Highly rated'.tr);
      reasons.add((s.indoor ? 'Indoor' : 'Outdoor').tr);
      if (s.free) reasons.add('Free'.tr);
      reasons.add('${s.tables} ${(s.tables == 1 ? 'table' : 'tables').tr}');
    }
    return reasons.take(3).toList();
  }

  // ---------------------------------------------------------------------------
  // Imperial formatting
  // ---------------------------------------------------------------------------

  /// 0.08 mi → "420 ft", 0.6 mi → "0.6 mi", 6.2 mi → "6.2 mi", 14 mi → "14 mi"
  String _formatDistance(double? km) {
    if (km == null) return '—';
    final mi = km / _kmPerMile;
    if (mi < 0.1) return '${(mi * 5280 / 10).round() * 10} ft';
    if (mi < 10) return '${mi.toStringAsFixed(1)} mi';
    return '${mi.round()} mi';
  }

  /// Rough travel estimate — walking under 1 mi (3 mph), otherwise ~22 mph city driving.
  String? _travelTime(double? km) {
    if (km == null) return null;
    final mi = km / _kmPerMile;
    if (mi < 1) return '${max(1, (mi / 3 * 60).round())} ${"min walk".tr}';
    return '${(mi / 22 * 60 + 3).round()} ${"min drive".tr}';
  }

  String _timeAgo(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now'.tr;
    if (d.inHours < 1) return '${d.inMinutes} ${"min ago".tr}';
    if (d.inDays < 1) return '${d.inHours} ${"h ago".tr}';
    return '${d.inDays} ${"d ago".tr}';
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  Future<void> _recordSpot(List<TTPlace> existing) async {
    if (_position == null) {
      await _startTracking();
      if (_position == null) {
        _snack(_locationError ?? 'Could not get your location.'.tr);
        return;
      }
    }

    Position pos = _position!;
    try {
      pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best),
      );
    } catch (_) {}

    // Warn about duplicates within ~150 ft.
    bool near(double lat, double lng) => Geolocator.distanceBetween(pos.latitude, pos.longitude, lat, lng) < 50;
    final nearbyNames = [
      ...existing.where((p) => near(p.lat, p.lng)).map((p) => p.name),
      ..._discovered.where((p) => near(p.lat, p.lng)).map((p) => p.name),
    ];
    if (nearbyNames.isNotEmpty && mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Spot already nearby'.tr),
          content: Text(
              '${"There is already a spot within 150 ft".tr}: "${nearbyNames.first}". ${"Record a new one anyway?".tr}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Record'.tr)),
          ],
        ),
      );
      if (proceed != true) return;
    }

    if (!mounted) return;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _RecordSpotSheet(position: pos),
    );
    if (saved == true) {
      UIHelpers.hapticScore();
      _snack('Spot recorded!'.tr);
    }
  }

  Future<void> _launch(Uri uri) async {
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) _snack('Could not open link.'.tr);
    } catch (_) {
      _snack('Could not open link.'.tr);
    }
  }

  String? _googlePlaceId(_Entry e) {
    final f = e.found;
    return (f != null && f.source == PlaceSource.google) ? f.id.substring(2) : null;
  }

  void _openDirections(_Entry e) {
    UIHelpers.hapticTap();
    final placeId = _googlePlaceId(e);
    _launch(Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${e.lat},${e.lng}'
        '${placeId != null ? '&destination_place_id=$placeId' : ''}'));
  }

  Future<void> _copyLink(_Entry e) async {
    final placeId = _googlePlaceId(e);
    final url = 'https://www.google.com/maps/search/?api=1&query=${e.lat},${e.lng}'
        '${placeId != null ? '&query_place_id=$placeId' : ''}';
    await Clipboard.setData(ClipboardData(text: '${e.name}\n$url'));
    UIHelpers.hapticTick();
    _snack('Link copied — share it with your hitting partner!'.tr);
  }

  void _call(String phone) => _launch(Uri(scheme: 'tel', path: phone.replaceAll(RegExp(r'[^0-9+]'), '')));

  void _openWebsite(String url) => _launch(Uri.parse(url.startsWith('http') ? url : 'https://$url'));

  Future<void> _rate(TTPlace p, int stars) async {
    final uid = _authService.currentUser?.uid;
    if (uid == null) return;
    UIHelpers.hapticTick();
    try {
      await FirebaseFirestore.instance.collection(kPlacesCollection).doc(p.id).update({'ratings.$uid': stars});
    } catch (e) {
      _snack('Could not save rating.'.tr);
    }
  }

  Future<void> _delete(TTPlace p) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete spot?'.tr),
        content: Text('${"This will remove".tr} "${p.name}" ${"for everyone.".tr}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete'.tr, style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await FirebaseFirestore.instance.collection(kPlacesCollection).doc(p.id).delete();
  }

  Future<void> _dismissNotice() async {
    setState(() => _noticeDismissed = true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_noticePrefKey, true);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
  }

  // ---------------------------------------------------------------------------
  // Theme helpers
  // ---------------------------------------------------------------------------

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _surface => _isDark ? const Color(0xFF0F1214) : const Color(0xFFF5F7F8);
  Color get _surfaceHigh => _isDark ? const Color(0xFF161A1D) : Colors.white;
  Color get _hairline => _isDark ? Colors.white.withValues(alpha: 0.07) : Colors.black.withValues(alpha: 0.06);
  Color get _textMuted => _isDark ? Colors.white60 : Colors.black54;
  Color get _textFaint => _isDark ? Colors.white38 : Colors.black38;

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance.collection(kPlacesCollection).limit(500).snapshots(),
      builder: (context, snap) {
        final spots = snap.hasData ? snap.data!.docs.map(TTPlace.fromDoc).toList() : <TTPlace>[];

        final all = [
          ..._discovered.map(_scoreFound),
          ...spots.map(_scoreSpot).where((e) => e.km == null || e.km! <= _radiusKm),
        ];
        final visible = all.where(_passesFilter).where(_matchesQuery).toList();
        _sortEntries(visible);

        final grouped = _sort == _SortMode.recommended && _query.isEmpty;
        final topPicks = grouped ? visible.take(min(3, visible.length)).toList() : <_Entry>[];
        final rest = visible.where((e) => !topPicks.contains(e)).toList();
        final loading = !_hasDiscovered && _locationError == null;

        final sorted = [...all]..sort((a, b) => b.score.compareTo(a.score));
        final radarTop = sorted.isNotEmpty ? sorted.first : null;

        return Scaffold(
          floatingActionButton: _buildFab(spots),
          body: RefreshIndicator(
            edgeOffset: 100,
            onRefresh: () => _startTracking(forceDiscover: true),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              slivers: [
                _buildAppBar(),
                _constrained(_buildHero(all, radarTop)),
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _PinnedControls(
                    // 12 top + 46 search + 12 gap + 36 chips + 10 bottom = 116, + 1px border + breathing room
                    height: 120,
                    builder: (context, overlaps) => _buildControls(overlaps),
                  ),
                ),
                if (_discoveryErrors.isNotEmpty)
                  _constrained(_buildNotice(
                    '${"Couldn't reach".tr} ${_discoveryErrors.join(' & ')}. ${"Pull down to retry.".tr}',
                    icon: Icons.wifi_off_rounded,
                    color: Colors.redAccent,
                  ))
                else if (!PlacesDiscoveryService.hasGoogleKey && !_noticeDismissed && _hasDiscovered)
                  _constrained(_buildNotice(
                    'Showing free OpenStreetMap data. Ratings, hours and more venues need a Google Places key.'.tr,
                    icon: Icons.auto_awesome_outlined,
                    color: _gold,
                    onClose: _dismissNotice,
                  )),
                if (loading)
                  _constrained(Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: _grid([for (int i = 0; i < 4; i++) const _SkeletonCard()]),
                  ))
                else if (visible.isEmpty)
                  _constrained(_buildEmptyState())
                else ...[
                  if (topPicks.isNotEmpty) ...[
                    _constrained(_sectionHeader('Top picks for you', Icons.auto_awesome_rounded, _gold, null)),
                    SliverToBoxAdapter(child: _buildTopPicks(topPicks)),
                  ],
                  if (grouped) ...[
                    ..._section('Dedicated Clubs', _Kind.club,
                        rest.where((e) => e.found?.category == PlaceCategory.club).toList()),
                    ..._section('Community & Social', _Kind.venue,
                        rest.where((e) => e.found?.category == PlaceCategory.venue).toList()),
                    ..._section('Outdoor Tables', _Kind.outdoor,
                        rest.where((e) => e.found?.category == PlaceCategory.outdoor).toList()),
                    ..._section('Recorded by Players', _Kind.spot, rest.where((e) => e.spot != null).toList()),
                  ] else ...[
                    _constrained(_sectionHeader(
                      _query.isNotEmpty ? 'Results' : (_sort == _SortMode.nearest ? 'Nearest first' : 'Top rated'),
                      _query.isNotEmpty ? Icons.search_rounded : Icons.sort_rounded,
                      _accent,
                      visible.length,
                    )),
                    _constrained(_grid(visible.map((e) => _buildCard(e)).toList())),
                  ],
                ],
                _constrained(_buildFooter()),
                const SliverToBoxAdapter(child: SizedBox(height: 110)),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Centers content at a comfortable reading width with page padding.
  Widget _constrained(Widget child) {
    return SliverToBoxAdapter(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 18), child: child),
        ),
      ),
    );
  }

  Widget _grid(List<Widget> children) {
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 1000 ? 3 : (c.maxWidth >= 640 ? 2 : 1);
      const gap = 14.0;
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: children.map((child) => SizedBox(width: w, child: child)).toList(),
      );
    });
  }

  List<Widget> _section(String title, _Kind kind, List<_Entry> items) {
    if (items.isEmpty) return const [];
    return [
      _constrained(_sectionHeader(title, kind.icon, kind.color, items.length)),
      _constrained(_grid(items.map((e) => _buildCard(e)).toList())),
    ];
  }

  Widget _sectionHeader(String title, IconData icon, Color color, int? count) {
    return Padding(
      padding: const EdgeInsets.only(top: 26, bottom: 12),
      child: Row(children: [
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(9)),
          child: Icon(icon, size: 15, color: color),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            title.tr,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: -0.2),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (count != null) ...[
          const SizedBox(width: 8),
          Text('$count', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: _textFaint)),
        ],
      ]),
    );
  }

  // ---------------------------------------------------------------------------
  // App bar, FAB
  // ---------------------------------------------------------------------------

  Widget _buildAppBar() {
    return SliverAppBar(
      pinned: true,
      centerTitle: false,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      surfaceTintColor: Colors.transparent,
      title: Text('Places to Play'.tr, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.3)),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: IconButton(
            tooltip: 'Refresh nearby places'.tr,
            onPressed: _discovering || _position == null ? null : () => _maybeDiscover(force: true),
            icon: AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: _discovering
                  ? const SizedBox(
                      key: ValueKey('spin'),
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: _accent))
                  : const Icon(Icons.refresh_rounded, key: ValueKey('icon')),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFab(List<TTPlace> spots) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(color: _accent.withValues(alpha: 0.4), blurRadius: 20, offset: const Offset(0, 8))],
      ),
      child: FloatingActionButton.extended(
        elevation: 0,
        backgroundColor: _accent,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        onPressed: () => _recordSpot(spots),
        icon: const Icon(Icons.add_location_alt_rounded),
        label: Text('Record spot'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Hero: radar + stats + radius
  // ---------------------------------------------------------------------------

  Widget _buildHero(List<_Entry> all, _Entry? radarTop) {
    final distances = all.map((e) => e.km).whereType<double>().toList()..sort();
    final clubs = all.where((e) => e.found?.category == PlaceCategory.club).length;

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _locationStatus(),
        const SizedBox(height: 14),
        Text(
          'Find your next\ntable.'.tr,
          style: const TextStyle(fontSize: 30, height: 1.1, fontWeight: FontWeight.w900, letterSpacing: -0.8, color: Colors.white),
        ),
        const SizedBox(height: 18),
        Row(children: [
          _heroStat(_hasDiscovered ? '${all.length}' : '–', 'places'.tr),
          _heroStat(distances.isEmpty ? '–' : _formatDistance(distances.first), 'nearest'.tr),
          _heroStat(_hasDiscovered ? '$clubs' : '–', (clubs == 1 ? 'club' : 'clubs').tr),
        ]),
        const SizedBox(height: 18),
        _radiusPicker(),
      ],
    );

    final radar = _Radar(
      entries: all,
      radiusKm: _radiusKm,
      radiusLabel: '${_radiusMi.round()} mi',
      highlight: radarTop,
      scanning: _discovering || _locating,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF0D3B37), Color(0xFF0A2A2E), Color(0xFF0B1A24)],
            ),
          ),
          child: Stack(children: [
            // Soft glow blobs
            Positioned(top: -60, right: -40, child: _glow(const Color(0xFF14B8A6), 220)),
            Positioned(bottom: -80, left: -50, child: _glow(const Color(0xFF6366F1), 200)),
            Padding(
              padding: const EdgeInsets.all(22),
              child: LayoutBuilder(builder: (context, c) {
                if (c.maxWidth >= 640) {
                  return Row(children: [
                    Expanded(child: info),
                    const SizedBox(width: 24),
                    SizedBox(width: 250, height: 250, child: radar),
                  ]);
                }
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  info,
                  const SizedBox(height: 20),
                  Center(child: SizedBox(width: 240, height: 240, child: radar)),
                ]);
              }),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _glow(Color c, double size) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [c.withValues(alpha: 0.35), c.withValues(alpha: 0)]),
        ),
      );

  Widget _locationStatus() {
    const style = TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.white70);
    if (_locating && _position == null) {
      return Row(children: [
        const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6, color: Colors.white70)),
        const SizedBox(width: 8),
        Text('Locating you…'.tr, style: style),
      ]);
    }
    if (_locationError != null) {
      return Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 6, children: [
        const Icon(Icons.location_off_rounded, size: 16, color: Color(0xFFFCA5A5)),
        Text(_locationError!, style: style.copyWith(color: const Color(0xFFFCA5A5))),
        _pillButton('Fix'.tr, () async {
          if (_deniedForever) {
            await Geolocator.openAppSettings();
          } else if (_serviceOff) {
            await Geolocator.openLocationSettings();
          }
          _startTracking();
        }),
      ]);
    }
    final pos = _position!;
    final accuracyFt = (pos.accuracy * 3.28084).round();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 7,
          height: 7,
          decoration: const BoxDecoration(color: Color(0xFF4ADE80), shape: BoxShape.circle),
        ),
        const SizedBox(width: 7),
        Text('${"GPS live".tr} · ±$accuracyFt ft', style: style),
      ]),
    );
  }

  Widget _pillButton(String label, VoidCallback onTap) {
    return Material(
      color: Colors.white.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          child: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12)),
        ),
      ),
    );
  }

  Widget _heroStat(String value, String label) {
    return Padding(
      padding: const EdgeInsets.only(right: 26),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: -0.5)),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.white60, fontWeight: FontWeight.w500)),
      ]),
    );
  }

  Widget _radiusPicker() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: _radiusOptionsMi.map((mi) {
            final selected = mi == _radiusMi;
            return GestureDetector(
              onTap: () => _setRadius(mi),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                decoration: BoxDecoration(
                  color: selected ? Colors.white : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${mi.round()} mi',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: selected ? const Color(0xFF0D3B37) : Colors.white70,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Pinned controls: search, sort, filters
  // ---------------------------------------------------------------------------

  Widget _buildControls(bool overlaps) {
    const sortLabels = {
      _SortMode.recommended: 'For you',
      _SortMode.nearest: 'Nearest',
      _SortMode.topRated: 'Top rated',
    };
    const sortIcons = {
      _SortMode.recommended: Icons.auto_awesome_rounded,
      _SortMode.nearest: Icons.near_me_rounded,
      _SortMode.topRated: Icons.star_rounded,
    };
    final filters = <_PlaceFilter, (String, IconData)>{
      _PlaceFilter.all: ('All', Icons.blur_on_rounded),
      _PlaceFilter.indoor: ('Indoor', Icons.home_work_rounded),
      _PlaceFilter.outdoor: ('Outdoor', Icons.park_rounded),
      _PlaceFilter.free: ('Free', Icons.money_off_rounded),
      if (_usedGoogle) _PlaceFilter.openNow: ('Open now', Icons.schedule_rounded),
    };

    final bg = Theme.of(context).scaffoldBackgroundColor;
    return ClipRect(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          decoration: BoxDecoration(
            color: bg.withValues(alpha: overlaps ? 0.82 : 1),
            border: Border(bottom: BorderSide(color: overlaps ? _hairline : Colors.transparent)),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
                child: Column(children: [
                  Row(children: [
                    Expanded(
                      child: SizedBox(
                        height: 46,
                        child: TextField(
                          controller: _searchController,
                          onChanged: (v) => setState(() => _query = v.trim()),
                          textInputAction: TextInputAction.search,
                          style: const TextStyle(fontSize: 15),
                          decoration: InputDecoration(
                            hintText: 'Search clubs, parks, venues'.tr,
                            hintStyle: TextStyle(color: _textFaint),
                            prefixIcon: Icon(Icons.search_rounded, color: _textMuted),
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.close_rounded, size: 20),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _query = '');
                                    },
                                  ),
                            contentPadding: EdgeInsets.zero,
                            filled: true,
                            fillColor: _surfaceHigh,
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: BorderSide(color: _hairline),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: const BorderSide(color: _accent, width: 1.5),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    PopupMenuButton<_SortMode>(
                      tooltip: 'Sort'.tr,
                      initialValue: _sort,
                      position: PopupMenuPosition.under,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      onSelected: (m) {
                        UIHelpers.hapticTick();
                        setState(() => _sort = m);
                      },
                      itemBuilder: (_) => _SortMode.values
                          .map((m) => PopupMenuItem(
                                value: m,
                                child: Row(children: [
                                  Icon(sortIcons[m], size: 18, color: m == _sort ? _accent : _textMuted),
                                  const SizedBox(width: 12),
                                  Text(sortLabels[m]!.tr,
                                      style: TextStyle(fontWeight: m == _sort ? FontWeight.w700 : FontWeight.w500)),
                                ]),
                              ))
                          .toList(),
                      child: Container(
                        height: 46,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: _surfaceHigh,
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(color: _hairline),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(sortIcons[_sort], size: 18, color: _accent),
                          const SizedBox(width: 8),
                          Text(sortLabels[_sort]!.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
                          const SizedBox(width: 2),
                          Icon(Icons.expand_more_rounded, size: 20, color: _textMuted),
                        ]),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: filters.entries.map((e) {
                        final selected = _filter == e.key;
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GestureDetector(
                            onTap: () {
                              UIHelpers.hapticTick();
                              setState(() => _filter = e.key);
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                              decoration: BoxDecoration(
                                color: selected ? _accent : _surfaceHigh,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: selected ? _accent : _hairline),
                              ),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(e.value.$2, size: 16, color: selected ? Colors.white : _textMuted),
                                const SizedBox(width: 6),
                                Text(
                                  e.value.$1.tr,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: selected ? Colors.white : null,
                                  ),
                                ),
                              ]),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNotice(String text, {required IconData icon, required Color color, VoidCallback? onClose}) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        padding: EdgeInsets.fromLTRB(14, 10, onClose != null ? 4 : 14, 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: _isDark ? 0.10 : 0.08),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, color: _textMuted, height: 1.35))),
          if (onClose != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Dismiss'.tr,
              onPressed: onClose,
              icon: Icon(Icons.close_rounded, size: 18, color: _textMuted),
            ),
        ]),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Top picks carousel
  // ---------------------------------------------------------------------------

  Widget _buildTopPicks(List<_Entry> picks) {
    return LayoutBuilder(builder: (context, c) {
      // Align carousel with the constrained content column.
      final inset = max(18.0, (c.maxWidth - 1100) / 2 + 18);
      final cardWidth = min(340.0, c.maxWidth - inset * 2 + (picks.length > 1 ? -30 : 0));
      return SizedBox(
        height: 238,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: inset),
          itemCount: picks.length,
          separatorBuilder: (_, _) => const SizedBox(width: 14),
          itemBuilder: (context, i) => SizedBox(width: cardWidth, child: _topPickCard(picks[i], i + 1)),
        ),
      );
    });
  }

  Widget _topPickCard(_Entry e, int rank) {
    final kind = _Kind.of(e);
    final f = e.found;
    final subtitle = [f?.typeLabel ?? kind.label.tr, if (f?.address != null) f!.address!].join(' · ');

    return Material(
      borderRadius: BorderRadius.circular(26),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showDetails(e),
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [kind.deep, Color.lerp(kind.deep, Colors.black, 0.55)!],
            ),
          ),
          child: Stack(children: [
            Positioned(
              right: -18,
              bottom: -30,
              child: Text(
                '$rank',
                style: TextStyle(
                  fontSize: 150,
                  height: 1,
                  fontWeight: FontWeight.w900,
                  color: Colors.white.withValues(alpha: 0.07),
                ),
              ),
            ),
            Positioned(top: -40, right: -30, child: _glow(kind.color, 160)),
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: rank == 1 ? _gold : Colors.white.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(rank == 1 ? Icons.emoji_events_rounded : Icons.auto_awesome_rounded,
                            size: 13, color: rank == 1 ? const Color(0xFF422006) : Colors.white),
                        const SizedBox(width: 4),
                        Text(
                          rank == 1 ? 'Best match'.tr : '#$rank',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: rank == 1 ? const Color(0xFF422006) : Colors.white,
                          ),
                        ),
                      ]),
                    ),
                    const Spacer(),
                    Icon(kind.icon, color: Colors.white.withValues(alpha: 0.85), size: 22),
                  ]),
                  const Spacer(),
                  Text(
                    e.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 20, height: 1.15, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -0.3),
                  ),
                  const SizedBox(height: 4),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, color: Colors.white70)),
                  const SizedBox(height: 12),
                  Row(children: [
                    _glassStat(Icons.near_me_rounded, _formatDistance(e.km)),
                    if (_travelTime(e.km) != null) ...[
                      const SizedBox(width: 6),
                      _glassStat(Icons.schedule_rounded, _travelTime(e.km)!),
                    ],
                    if (e.rating != null) ...[
                      const SizedBox(width: 6),
                      _glassStat(Icons.star_rounded, e.rating!.toStringAsFixed(1), iconColor: _gold),
                    ],
                  ]),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _glassStat(IconData icon, String text, {Color iconColor = Colors.white}) {
    return Flexible(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: iconColor),
          const SizedBox(width: 4),
          Flexible(
            child: Text(text,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white)),
          ),
        ]),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Place card
  // ---------------------------------------------------------------------------

  Widget _buildCard(_Entry e) {
    final kind = _Kind.of(e);
    final f = e.found;
    final s = e.spot;
    final subtitle = [f?.typeLabel ?? kind.label.tr, if (f?.address != null) f!.address!].join(' · ');
    final description = f?.summary ?? (s?.notes.isNotEmpty == true ? s!.notes : null);

    return Material(
      color: _surface,
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: f != null ? () => _showDetails(e) : null,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: _hairline),
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(15),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [kind.color, kind.deep],
                    ),
                    boxShadow: [
                      BoxShadow(color: kind.color.withValues(alpha: 0.3), blurRadius: 12, offset: const Offset(0, 4)),
                    ],
                  ),
                  child: Icon(kind.icon, color: Colors.white, size: 23),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(e.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
                    const SizedBox(height: 3),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: _textMuted)),
                  ]),
                ),
                const SizedBox(width: 10),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(_formatDistance(e.km),
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: kind.color, letterSpacing: -0.3)),
                  if (_travelTime(e.km) != null)
                    Text(_travelTime(e.km)!, style: TextStyle(fontSize: 11, color: _textFaint)),
                ]),
              ]),
              if (e.rating != null || f?.openNow != null) ...[
                const SizedBox(height: 12),
                Wrap(spacing: 14, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  if (e.rating != null) _ratingRow(e.rating!, e.ratingCount),
                  if (f?.openNow != null) _openBadge(f!.openNow!),
                ]),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _reasonsFor(e).map((r) => _chip(r, kind.color)).toList(),
              ),
              if (description != null) ...[
                const SizedBox(height: 12),
                Text(description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, height: 1.45, color: _textMuted)),
              ],
              if (s != null) ...[
                const SizedBox(height: 12),
                _myRatingRow(s),
              ],
              const SizedBox(height: 14),
              _actionRow(e, kind),
              if (s != null && s.addedByName.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('${"Recorded by".tr} ${s.addedByName}', style: TextStyle(fontSize: 11, color: _textFaint)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: _isDark ? 0.12 : 0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
    );
  }

  Widget _openBadge(bool open) {
    final c = open ? const Color(0xFF22C55E) : const Color(0xFFF87171);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 7, height: 7, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
      const SizedBox(width: 6),
      Text((open ? 'Open now' : 'Closed').tr, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c)),
    ]);
  }

  Widget _ratingRow(double rating, int count) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text(rating.toStringAsFixed(1), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
      const SizedBox(width: 5),
      ...List.generate(5, (i) {
        final v = rating - i;
        return Icon(
          v >= 0.75 ? Icons.star_rounded : (v >= 0.25 ? Icons.star_half_rounded : Icons.star_outline_rounded),
          size: 16,
          color: _gold,
        );
      }),
      const SizedBox(width: 5),
      Text('($count)', style: TextStyle(fontSize: 12, color: _textFaint)),
    ]);
  }

  Widget _myRatingRow(TTPlace s) {
    final uid = _authService.currentUser?.uid;
    final myRating = uid != null ? (s.ratings[uid] ?? 0) : 0;
    return Row(children: [
      Text('Your rating'.tr, style: TextStyle(fontSize: 12, color: _textMuted)),
      const SizedBox(width: 8),
      ...List.generate(5, (i) {
        final star = i + 1;
        return InkResponse(
          radius: 18,
          onTap: () => _rate(s, star),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1),
            child: Icon(star <= myRating ? Icons.star_rounded : Icons.star_outline_rounded, size: 24, color: _gold),
          ),
        );
      }),
    ]);
  }

  Widget _actionRow(_Entry e, _Kind kind) {
    final f = e.found;
    final s = e.spot;
    final uid = _authService.currentUser?.uid;

    Widget circle(IconData icon, String tip, VoidCallback onTap, {Color? color}) => Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Tooltip(
            message: tip,
            child: Material(
              color: _isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.05),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: SizedBox(width: 42, height: 42, child: Icon(icon, size: 19, color: color ?? _textMuted)),
              ),
            ),
          ),
        );

    return Row(children: [
      Expanded(
        child: SizedBox(
          height: 42,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: kind.color.withValues(alpha: _isDark ? 0.18 : 0.14),
              foregroundColor: _isDark ? kind.color : kind.deep,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(21)),
            ),
            onPressed: () => _openDirections(e),
            icon: const Icon(Icons.directions_rounded, size: 19),
            label: Text('Directions'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
        ),
      ),
      if (f?.phone != null) circle(Icons.call_rounded, 'Call'.tr, () => _call(f!.phone!)),
      if (f?.website != null) circle(Icons.language_rounded, 'Website'.tr, () => _openWebsite(f!.website!)),
      circle(Icons.ios_share_rounded, 'Copy link'.tr, () => _copyLink(e)),
      if (s != null && s.addedBy == uid)
        circle(Icons.delete_outline_rounded, 'Delete'.tr, () => _delete(s), color: Colors.redAccent),
    ]);
  }

  // ---------------------------------------------------------------------------
  // Details sheet
  // ---------------------------------------------------------------------------

  void _showDetails(_Entry e) {
    final kind = _Kind.of(e);
    final f = e.found;
    final s = e.spot;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85, maxWidth: 640),
          child: Container(
            decoration: BoxDecoration(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
            ),
            clipBehavior: Clip.antiAlias,
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                // Gradient banner
                Container(
                  padding: const EdgeInsets.fromLTRB(22, 14, 22, 22),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [kind.deep, Color.lerp(kind.deep, Colors.black, 0.6)!],
                    ),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2)),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(children: [
                      Container(
                        width: 54,
                        height: 54,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(17),
                        ),
                        child: Icon(kind.icon, color: Colors.white, size: 28),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(e.name,
                              style: const TextStyle(
                                  fontSize: 21, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -0.3)),
                          const SizedBox(height: 2),
                          Text(f?.typeLabel ?? kind.label.tr, style: const TextStyle(color: Colors.white70)),
                        ]),
                      ),
                    ]),
                    const SizedBox(height: 16),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      _glassChip(Icons.near_me_rounded, _formatDistance(e.km)),
                      if (_travelTime(e.km) != null) _glassChip(Icons.schedule_rounded, _travelTime(e.km)!),
                      if (e.rating != null)
                        _glassChip(Icons.star_rounded, '${e.rating!.toStringAsFixed(1)} (${e.ratingCount})',
                            iconColor: _gold),
                      if (f?.openNow != null)
                        _glassChip(Icons.circle, (f!.openNow! ? 'Open now' : 'Closed').tr,
                            iconColor: f.openNow! ? const Color(0xFF4ADE80) : const Color(0xFFF87171)),
                    ]),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 18, 22, 28),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (f?.address != null) _detailLine(Icons.place_outlined, f!.address!),
                    if (f?.phone != null) _detailLine(Icons.call_outlined, f!.phone!),
                    if (f?.website != null) _detailLine(Icons.language_rounded, f!.website!),
                    if (f?.summary != null || (s?.notes.isNotEmpty ?? false)) ...[
                      const SizedBox(height: 10),
                      Text(f?.summary ?? s!.notes, style: const TextStyle(fontSize: 14.5, height: 1.5)),
                    ],
                    if (f != null && f.hours.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      const Text('Hours', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: _surface, borderRadius: BorderRadius.circular(16)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: f.hours
                              .map((h) => Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 3),
                                    child: Text(h, style: TextStyle(fontSize: 13, color: _textMuted)),
                                  ))
                              .toList(),
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),
                    _actionRow(e, kind),
                  ]),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _glassChip(IconData icon, String text, {Color iconColor = Colors.white}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(12)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: icon == Icons.circle ? 9 : 14, color: iconColor),
        const SizedBox(width: 6),
        Text(text, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.white)),
      ]),
    );
  }

  Widget _detailLine(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Icon(icon, size: 18, color: _textMuted),
        const SizedBox(width: 12),
        Expanded(child: Text(text, style: TextStyle(fontSize: 14, color: _textMuted))),
      ]),
    );
  }

  // ---------------------------------------------------------------------------
  // Empty state & footer
  // ---------------------------------------------------------------------------

  Widget _buildEmptyState() {
    final filtered = _filter != _PlaceFilter.all || _query.isNotEmpty;
    final canWiden = _radiusMi < _radiusOptionsMi.last;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(children: [
        Container(
          width: 96,
          height: 96,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(colors: [_accent.withValues(alpha: 0.25), _accent.withValues(alpha: 0.05)]),
          ),
          child: const Icon(Icons.travel_explore_rounded, size: 44, color: _accent),
        ),
        const SizedBox(height: 18),
        Text((filtered ? 'No places match' : 'Nothing nearby yet').tr,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Text(
            (filtered
                    ? 'Try a different filter or search term.'
                    : 'Widen your search radius, or stand next to a table and tap "Record spot" to add it for everyone.')
                .tr,
            textAlign: TextAlign.center,
            style: TextStyle(color: _textMuted, height: 1.4),
          ),
        ),
        const SizedBox(height: 18),
        if (filtered)
          OutlinedButton(
            onPressed: () {
              _searchController.clear();
              setState(() {
                _filter = _PlaceFilter.all;
                _query = '';
              });
            },
            child: Text('Clear filters'.tr),
          )
        else if (canWiden)
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _accent),
            onPressed: () => _setRadius(_radiusOptionsMi.firstWhere((r) => r > _radiusMi)),
            icon: const Icon(Icons.zoom_out_map_rounded, size: 18),
            label: Text('Search wider'.tr),
          ),
      ]),
    );
  }

  Widget _buildFooter() {
    final style = TextStyle(fontSize: 11, color: _textFaint, height: 1.6);
    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Column(children: [
        if (_fetchedAt != null) Text('${"Updated".tr} ${_timeAgo(_fetchedAt!)}', style: style),
        if (_usedGoogle) Text('Venue data powered by Google', style: style),
        Text('Map data © OpenStreetMap contributors', style: style),
      ]),
    );
  }
}

// ============================================================================
// Pinned header delegate
// ============================================================================

class _PinnedControls extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget Function(BuildContext context, bool overlaps) builder;
  _PinnedControls({required this.height, required this.builder});

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) =>
      SizedBox.expand(child: builder(context, overlapsContent));

  // Rebuild every time so search/filter state stays in sync.
  @override
  bool shouldRebuild(covariant _PinnedControls oldDelegate) => true;
}

// ============================================================================
// Radar
// ============================================================================

/// Animated radar that plots each place by its compass bearing and distance.
class _Radar extends StatefulWidget {
  final List<_Entry> entries;
  final double radiusKm;
  final String radiusLabel;
  final _Entry? highlight;
  final bool scanning;
  const _Radar({
    required this.entries,
    required this.radiusKm,
    required this.radiusLabel,
    required this.highlight,
    required this.scanning,
  });

  @override
  State<_Radar> createState() => _RadarState();
}

class _RadarState extends State<_Radar> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 4))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => CustomPaint(
          painter: _RadarPainter(
            entries: widget.entries,
            radiusKm: widget.radiusKm,
            radiusLabel: widget.radiusLabel,
            highlight: widget.highlight,
            sweep: _c.value,
            scanning: widget.scanning,
          ),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final List<_Entry> entries;
  final double radiusKm;
  final String radiusLabel;
  final _Entry? highlight;
  final double sweep;
  final bool scanning;

  _RadarPainter({
    required this.entries,
    required this.radiusKm,
    required this.radiusLabel,
    required this.highlight,
    required this.sweep,
    required this.scanning,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = min(size.width, size.height) / 2 - 4;
    const teal = Color(0xFF2DD4BF);

    // Disc
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(colors: [
          teal.withValues(alpha: 0.10),
          teal.withValues(alpha: 0.02),
        ]).createShader(Rect.fromCircle(center: c, radius: r)),
    );

    // Rings
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: 0.10);
    for (final f in [1 / 3, 2 / 3, 1.0]) {
      canvas.drawCircle(c, r * f, ring);
    }
    // Cross hairs
    canvas.drawLine(Offset(c.dx - r, c.dy), Offset(c.dx + r, c.dy), ring);
    canvas.drawLine(Offset(c.dx, c.dy - r), Offset(c.dx, c.dy + r), ring);

    // Sweep (faster & brighter while scanning)
    final angle = sweep * 2 * pi * (scanning ? 2 : 1) - pi / 2;
    final sweepPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: pi / 2,
        colors: [teal.withValues(alpha: 0), teal.withValues(alpha: scanning ? 0.45 : 0.28)],
        transform: GradientRotation(angle - pi / 2),
      ).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawArc(Rect.fromCircle(center: c, radius: r), angle - pi / 2, pi / 2, true, sweepPaint);

    // Labels
    _text(canvas, 'N', Offset(c.dx, c.dy - r + 9), 10, Colors.white54, bold: true);
    _text(canvas, radiusLabel, Offset(c.dx + r * 0.72, c.dy + r * 0.80), 10, Colors.white38);

    // Places
    for (final e in entries) {
      if (e.km == null || e.bearing == null) continue;
      // sqrt spreads out the nearby cluster for readability
      final dist = sqrt((e.km! / radiusKm).clamp(0.0, 1.0)) * (r - 6);
      final theta = e.bearing! * pi / 180;
      final p = Offset(c.dx + dist * sin(theta), c.dy - dist * cos(theta));
      final color = _Kind.of(e).color;
      final isTop = identical(e, highlight) || (highlight != null && e.name == highlight!.name && e.lat == highlight!.lat);

      // Glow when the sweep passes over it
      final pointAngle = atan2(p.dy - c.dy, p.dx - c.dx);
      final diff = ((angle - pointAngle) % (2 * pi) + 2 * pi) % (2 * pi);
      final lit = diff < 0.9 ? 1 - diff / 0.9 : 0.0;

      canvas.drawCircle(p, (isTop ? 11 : 7) + 5 * lit, Paint()..color = color.withValues(alpha: 0.18 + 0.25 * lit));
      canvas.drawCircle(p, isTop ? 5.5 : 3.8, Paint()..color = color);
      if (isTop) {
        canvas.drawCircle(
          p,
          8.5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = const Color(0xFFFBBF24),
        );
      }
    }

    // You
    canvas.drawCircle(c, 12, Paint()..color = Colors.white.withValues(alpha: 0.12));
    canvas.drawCircle(c, 6, Paint()..color = Colors.white);
    canvas.drawCircle(c, 4, Paint()..color = const Color(0xFF14B8A6));
  }

  void _text(Canvas canvas, String s, Offset center, double size, Color color, {bool bold = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontSize: size, color: color, fontWeight: bold ? FontWeight.w800 : FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) => true;
}

// ============================================================================
// Skeleton
// ============================================================================

class _SkeletonCard extends StatefulWidget {
  const _SkeletonCard();

  @override
  State<_SkeletonCard> createState() => _SkeletonCardState();
}

class _SkeletonCardState extends State<_SkeletonCard> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1000))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final block = isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.06);
    Widget bar(double w, double h, {double radius = 7}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(color: block, borderRadius: BorderRadius.circular(radius)),
        );

    return FadeTransition(
      opacity: Tween(begin: 0.45, end: 1.0).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF0F1214) : const Color(0xFFF5F7F8),
          borderRadius: BorderRadius.circular(22),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            bar(46, 46, radius: 15),
            const SizedBox(width: 13),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                bar(170, 14),
                const SizedBox(height: 8),
                bar(110, 10),
              ]),
            ),
            bar(48, 18),
          ]),
          const SizedBox(height: 16),
          Row(children: [bar(70, 20), const SizedBox(width: 6), bar(60, 20)]),
          const SizedBox(height: 14),
          bar(double.infinity, 10),
          const SizedBox(height: 7),
          bar(220, 10),
          const SizedBox(height: 16),
          bar(double.infinity, 42, radius: 21),
        ]),
      ),
    );
  }
}

// ============================================================================
// Record sheet
// ============================================================================

class _RecordSpotSheet extends StatefulWidget {
  final Position position;
  const _RecordSpotSheet({required this.position});

  @override
  State<_RecordSpotSheet> createState() => _RecordSpotSheetState();
}

class _RecordSpotSheetState extends State<_RecordSpotSheet> {
  static const Color _accent = Color(0xFF14B8A6);

  final _nameController = TextEditingController();
  final _notesController = TextEditingController();
  bool _indoor = false;
  bool _free = true;
  int _tables = 1;
  bool _saving = false;

  @override
  void dispose() {
    _nameController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    setState(() => _saving = true);
    final user = AuthService().currentUser;
    try {
      await FirebaseFirestore.instance.collection(kPlacesCollection).add({
        'name': name,
        'notes': _notesController.text.trim(),
        'lat': widget.position.latitude,
        'lng': widget.position.longitude,
        'accuracy': widget.position.accuracy,
        'indoor': _indoor,
        'free': _free,
        'tables': _tables,
        'addedBy': user?.uid ?? '',
        'addedByName': user?.displayName ?? '',
        'ratings': <String, int>{},
        'createdAt': FieldValue.serverTimestamp(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save spot.'.tr)));
    }
  }

  Widget _toggle(String label, IconData icon, bool selected, VoidCallback onTap) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: selected ? _accent.withValues(alpha: 0.15) : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? _accent : (isDark ? Colors.white12 : Colors.black12),
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 18, color: selected ? _accent : null),
            const SizedBox(width: 8),
            Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: selected ? _accent : null)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pos = widget.position;
    final accuracyFt = (pos.accuracy * 3.28084).round();
    final inputDecoration = InputDecoration(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _accent, width: 1.6),
      ),
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(22, 0, 22, MediaQuery.of(context).viewInsets.bottom + 22),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Record a spot'.tr,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.3)),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: (pos.accuracy > 50 ? Colors.orange : _accent).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(pos.accuracy > 50 ? Icons.gps_not_fixed_rounded : Icons.gps_fixed_rounded,
                    size: 15, color: pos.accuracy > 50 ? Colors.orange : _accent),
                const SizedBox(width: 6),
                Text(
                  pos.accuracy > 50
                      ? '${"Low GPS accuracy".tr} (±$accuracyFt ft) — ${"step outside for a better fix".tr}'
                      : '${"Pinned to within".tr} ±$accuracyFt ft',
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w600, color: pos.accuracy > 50 ? Colors.orange : _accent),
                ),
              ]),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _nameController,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: inputDecoration.copyWith(
                labelText: 'Name'.tr,
                hintText: 'e.g. Riverside Park tables'.tr,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 14),
            Row(children: [
              _toggle('Outdoor'.tr, Icons.park_rounded, !_indoor, () => setState(() => _indoor = false)),
              const SizedBox(width: 10),
              _toggle('Indoor'.tr, Icons.home_work_rounded, _indoor, () => setState(() => _indoor = true)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              _toggle('Free'.tr, Icons.money_off_rounded, _free, () => setState(() => _free = true)),
              const SizedBox(width: 10),
              _toggle('Paid'.tr, Icons.attach_money_rounded, !_free, () => setState(() => _free = false)),
            ]),
            const SizedBox(height: 14),
            Row(children: [
              Text('Tables'.tr, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              const Spacer(),
              IconButton.filledTonal(
                onPressed: _tables > 1 ? () => setState(() => _tables--) : null,
                icon: const Icon(Icons.remove_rounded),
              ),
              SizedBox(
                width: 44,
                child: Text('$_tables',
                    textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
              ),
              IconButton.filledTonal(
                onPressed: _tables < 50 ? () => setState(() => _tables++) : null,
                icon: const Icon(Icons.add_rounded),
              ),
            ]),
            const SizedBox(height: 14),
            TextField(
              controller: _notesController,
              maxLines: 3,
              decoration: inputDecoration.copyWith(
                labelText: 'Notes (optional)'.tr,
                hintText: 'Bring your own net, busy on weekends…'.tr,
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: _accent,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                onPressed: _saving || _nameController.text.trim().isEmpty ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.check_rounded),
                label: Text('Save spot'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
