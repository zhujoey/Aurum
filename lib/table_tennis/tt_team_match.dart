import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:aurum/auth_service.dart';
import 'package:aurum/language_service.dart';
import 'tt_scoreboard.dart';
import 'tt_team_formats.dart';

/// Runs one team tie (a bracket match between two teams) in a table tennis team tournament.
///
/// Firestore: `clubs/{clubId}/tournaments/{tournamentId}/team_ties/{matchId}`
///
/// * A/B/C systems (ITTF Championships, Olympic, Swaythling, Corbillon, 3-Match):
///   lineup → individual best-of-5 matches in ITTF order → first to 3 (or 2) match wins.
/// * ITTF Mixed Team World Cup (2026): coin toss → gendered lineup → 3 games per match
///   → first team to 8 total games.
///
/// When the tie is decided the result is written to the bracket via
/// [AuthService.recordTournamentMatchResult], which advances the winning team.
class TeamTiePage extends StatefulWidget {
  final String clubId;
  final String tournamentId;
  final String matchId;
  final String system;
  final String roundName;

  /// Team entries: `{uid: 'team_<id>', username: <team name>, roster: [{uid, username, gender}]}`
  final Map<String, dynamic> team1;
  final Map<String, dynamic> team2;

  const TeamTiePage({
    super.key,
    required this.clubId,
    required this.tournamentId,
    required this.matchId,
    required this.system,
    required this.team1,
    required this.team2,
    this.roundName = '',
  });

  @override
  State<TeamTiePage> createState() => _TeamTiePageState();
}

class _TeamTiePageState extends State<TeamTiePage> {
  late final DocumentReference<Map<String, dynamic>> _ref = FirebaseFirestore.instance
      .collection('clubs')
      .doc(widget.clubId)
      .collection('tournaments')
      .doc(widget.tournamentId)
      .collection('team_ties')
      .doc(widget.matchId);

  bool _canManage = false;
  bool _busy = false;

  // Lineup being edited (uids keyed by slot)
  final Map<String, String?> _slots1 = {};
  final Map<String, String?> _slots2 = {};

  bool get _isWC => tieKindFor(widget.system) == TieKind.mixedWorldCup;
  bool get _isMltt => tieKindFor(widget.system) == TieKind.mltt;

  /// Ties scored by games/team points (Mixed World Cup, MLTT) rather than match wins.
  bool get _countsGames => _isWC || _isMltt;

  int get _target => _isWC
      ? kMixedWorldCupTargetGames
      : _isMltt
          ? kMlttTargetPoints
          : tieTargetWins(widget.system);
  String get _team1Name => (widget.team1['username'] ?? 'Team 1').toString();
  String get _team2Name => (widget.team2['username'] ?? 'Team 2').toString();

  List<Map<String, dynamic>> _roster(Map<String, dynamic> team) =>
      List<Map<String, dynamic>>.from((team['roster'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)));

  @override
  void initState() {
    super.initState();
    _loadPermissions();
  }

  Future<void> _loadPermissions() async {
    final uid = AuthService().currentUser?.uid;
    if (uid == null) return;
    final db = FirebaseFirestore.instance;
    final results = await Future.wait([
      db.collection('clubs').doc(widget.clubId).get(),
      db.collection('clubs').doc(widget.clubId).collection('tournaments').doc(widget.tournamentId).get(),
      db.collection('clubs').doc(widget.clubId).collection('members').doc(uid).get(),
    ]);
    final clubOwner = results[0].data()?['ownerUid'];
    final tourOwner = results[1].data()?['ownerUid'];
    final role = results[2].data()?['role'];
    if (!mounted) return;
    setState(() => _canManage = uid == clubOwner || uid == tourOwner || role == 'owner' || role == 'manager');
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: error ? Colors.redAccent : null),
    );
  }

  // ===========================================================================
  // Build
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('$_team1Name vs $_team2Name', overflow: TextOverflow.ellipsis),
        actions: [
          if (hasTeamFormatRules(widget.system))
            IconButton(
              tooltip: 'Format rules'.tr,
              icon: const Icon(Icons.menu_book_rounded),
              onPressed: () => showTeamFormatRules(context, widget.system),
            ),
        ],
      ),
      body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _ref.snapshots(),
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final data = snap.data!.data() ?? {};
          final String phase = data['phase'] ?? 'lineup';
          final Map? toss = data['toss'] as Map?;

          Widget body;
          if (_isWC && (toss == null || toss['choice'] == null)) {
            body = _buildToss(toss);
          } else if (phase == 'lineup') {
            body = _buildLineupEditor(toss);
          } else {
            body = _buildDashboard(data);
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(data),
                    const SizedBox(height: 16),
                    body,
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ===========================================================================
  // Header
  // ===========================================================================

  Widget _buildHeader(Map<String, dynamic> data) {
    final int s1 = (data['score1'] as num?)?.toInt() ?? 0;
    final int s2 = (data['score2'] as num?)?.toInt() ?? 0;
    final int winner = (data['winner'] as num?)?.toInt() ?? 0;
    final accent = Theme.of(context).colorScheme.primary;
    final target = _isWC
        ? '${"First to".tr} $kMixedWorldCupTargetGames ${"games".tr}'
        : _isMltt
            ? '$kMlttTotalPoints ${"team points available · first to".tr} $kMlttTargetPoints ${"wins".tr}'
            : '${"First to".tr} ${tieTargetWins(widget.system)} ${"match wins".tr}';

    Widget side(String name, int score, bool won) => Expanded(
          child: Column(children: [
            Text(name, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(height: 6),
            Text('$score',
                style: TextStyle(fontSize: 44, fontWeight: FontWeight.w900, color: won ? Colors.green : accent)),
            if (won)
              const Chip(
                avatar: Icon(Icons.emoji_events, color: Colors.amber, size: 18),
                label: Text('Winner', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
          ]),
        );

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: accent.withValues(alpha: 0.4))),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Text(widget.system.toUpperCase(),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: Theme.of(context).hintColor)),
          if (widget.roundName.isNotEmpty)
            Text(widget.roundName, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            side(_team1Name, s1, winner == 1),
            Padding(
              padding: const EdgeInsets.only(top: 28),
              child: Text('VS', style: TextStyle(fontWeight: FontWeight.w900, color: Theme.of(context).hintColor)),
            ),
            side(_team2Name, s2, winner == 2),
          ]),
          const SizedBox(height: 6),
          Text(target, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
        ]),
      ),
    );
  }

  // ===========================================================================
  // Coin toss (Mixed Team World Cup)
  // ===========================================================================

  Widget _buildToss(Map? toss) {
    final int? winner = (toss?['winner'] as num?)?.toInt();
    final winnerName = winner == 1 ? _team1Name : (winner == 2 ? _team2Name : null);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Icon(Icons.toll_rounded, size: 48, color: Colors.amber),
          const SizedBox(height: 10),
          Text('Coin Toss'.tr, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(
            "Mixed doubles always opens the tie. The toss winner chooses whether the women's or men's match comes next, which also sets the order of the gender doubles."
                .tr,
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).hintColor, height: 1.4),
          ),
          const SizedBox(height: 18),
          if (winnerName == null) ...[
            if (_canManage)
              FilledButton.icon(
                icon: const Icon(Icons.casino_rounded),
                label: Text('Flip coin'.tr),
                onPressed: _busy
                    ? null
                    : () async {
                        HapticFeedback.mediumImpact();
                        final w = Random().nextBool() ? 1 : 2;
                        await _ref.set({'toss': {'winner': w}, 'phase': 'lineup', 'system': widget.system}, SetOptions(merge: true));
                      },
              )
            else
              Text('Waiting for the organizer to flip the coin…'.tr, textAlign: TextAlign.center),
          ] else ...[
            Text('$winnerName ${"won the toss!".tr}',
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.green)),
            const SizedBox(height: 12),
            if (_canManage) ...[
              Text('$winnerName ${"chooses:".tr}', textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _ref.set({'toss': {'winner': winner, 'choice': 'women'}}, SetOptions(merge: true)),
                    child: Text("Women's first".tr),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _ref.set({'toss': {'winner': winner, 'choice': 'men'}}, SetOptions(merge: true)),
                    child: Text("Men's first".tr),
                  ),
                ),
              ]),
            ] else
              Text('Waiting for the toss winner\'s choice…'.tr, textAlign: TextAlign.center),
          ],
        ]),
      ),
    );
  }

  // ===========================================================================
  // Lineup
  // ===========================================================================

  /// Slot definitions: (key, label, required gender or null, optional?)
  List<(String, String, String?, bool)> get _slotDefs {
    if (_isWC) {
      return const [
        ('XD_M', 'Mixed Doubles — Man', 'Male', false),
        ('XD_F', 'Mixed Doubles — Woman', 'Female', false),
        ('WS', "Women's Singles", 'Female', false),
        ('MS', "Men's Singles", 'Male', false),
        ('WD1', "Women's Doubles — Player 1", 'Female', false),
        ('WD2', "Women's Doubles — Player 2", 'Female', false),
        ('MD1', "Men's Doubles — Player 1", 'Male', false),
        ('MD2', "Men's Doubles — Player 2", 'Male', false),
      ];
    }
    if (_isMltt) {
      return const [
        ('M1', 'Matchup 1 — Singles', null, false),
        ('M2', 'Matchup 2 — Singles', null, false),
        ('M3a', 'Matchup 3 — Doubles player 1', null, false),
        ('M3b', 'Matchup 3 — Doubles player 2', null, false),
        ('M4', 'Matchup 4 — Singles', null, false),
        ('M5', 'Matchup 5 — Singles', null, false),
      ];
    }
    final s = widget.system;
    // C is optional for 3-Match and for 2-player 4 Singles + 1 Doubles teams.
    final cOptional = s.startsWith('3-Match') || s == kFourSinglesOneDoubles;
    return [
      ('A', 'Position A', null, false),
      ('B', 'Position B', null, false),
      ('C', 'Position C', null, cOptional),
      if (s == kSixSinglesOneDoubles) ...const [
        ('D1', 'Doubles player 1', null, false),
        ('D2', 'Doubles player 2', null, false),
      ],
    ];
  }

  Widget _buildLineupEditor(Map? toss) {
    if (!_canManage) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text('Waiting for the organizer to submit team lineups…'.tr, textAlign: TextAlign.center),
        ),
      );
    }

    Widget teamCard(String name, Map<String, dynamic> team, Map<String, String?> slots, bool isTeam2) {
      final roster = _roster(team);
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('$name ${"lineup".tr}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 12),
            ..._slotDefs.map((def) {
              final (key, label, gender, optional) = def;
              const team2Letters = {'A': 'X', 'B': 'Y', 'C': 'Z'};
              final displayLabel =
                  isTeam2 && team2Letters.containsKey(key) ? '$label (${team2Letters[key]})' : label;
              final options = roster.where((p) => gender == null || p['gender'] == gender).toList();
              final current = slots[key];
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: options.any((p) => p['uid'] == current) ? current : null,
                  decoration: InputDecoration(
                    labelText: '${displayLabel.tr}${optional ? " (${"optional".tr})" : ""}',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    if (optional) DropdownMenuItem<String>(value: null, child: Text('—'.tr)),
                    ...options.map((p) => DropdownMenuItem<String>(
                          value: p['uid'] as String,
                          child: Text('${p['username']}${p['gender'] == 'Male' ? ' ♂' : p['gender'] == 'Female' ? ' ♀' : ''}'),
                        )),
                  ],
                  onChanged: (v) => setState(() => slots[key] = v),
                ),
              );
            }),
          ]),
        ),
      );
    }

    String tossSummary() {
      if (!_isWC || toss == null) return '';
      final w = toss['winner'] == 1 ? _team1Name : _team2Name;
      return '$w ${"won the toss and chose".tr} ${toss['choice'] == 'women' ? "Women's first".tr : "Men's first".tr}.';
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_isWC)
        Card(
          color: Colors.amber.withValues(alpha: 0.12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              const Icon(Icons.toll_rounded, color: Colors.amber),
              const SizedBox(width: 10),
              Expanded(child: Text(tossSummary())),
            ]),
          ),
        ),
      Text(
        (_isWC
                ? 'Each player may play at most two individual matches, and mixed doubles players cannot play singles.'
                : _isMltt
                    ? 'Choose who plays each Stage One matchup. The Golden Game rotates all five players and is scored as one race to 21.'
                    : 'Captains nominate players. Team 1 plays as A/B/C, Team 2 as X/Y/Z.')
            .tr,
        style: TextStyle(color: Theme.of(context).hintColor, fontSize: 13),
      ),
      const SizedBox(height: 12),
      teamCard(_team1Name, widget.team1, _slots1, false),
      teamCard(_team2Name, widget.team2, _slots2, true),
      const SizedBox(height: 8),
      FilledButton.icon(
        icon: const Icon(Icons.check_circle),
        label: Text('Confirm lineups & start tie'.tr),
        style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
        onPressed: _busy ? null : () => _submitLineups(toss),
      ),
    ]);
  }

  Map<String, dynamic>? _playerByUid(Map<String, dynamic> team, String? uid) {
    if (uid == null) return null;
    for (final p in _roster(team)) {
      if (p['uid'] == uid) return p;
    }
    return null;
  }

  String? _validateSlots(String teamName, Map<String, String?> slots) {
    for (final (key, label, _, optional) in _slotDefs) {
      if (!optional && slots[key] == null) return '$teamName: ${"choose a player for".tr} ${label.tr}.';
    }
    if (_isWC) {
      if (slots['WD1'] == slots['WD2']) return "$teamName: ${"women's doubles needs two different players.".tr}";
      if (slots['MD1'] == slots['MD2']) return "$teamName: ${"men's doubles needs two different players.".tr}";
      final xd = {slots['XD_M'], slots['XD_F']};
      if (xd.contains(slots['WS']) || xd.contains(slots['MS'])) {
        return '$teamName: ${"mixed doubles players cannot play in the singles matches.".tr}';
      }
      final counts = <String, int>{};
      for (final v in slots.values.whereType<String>()) {
        counts[v] = (counts[v] ?? 0) + 1;
      }
      if (counts.values.any((c) => c > 2)) {
        return '$teamName: ${"a player can compete in at most two individual matches per tie.".tr}';
      }
    } else if (_isMltt) {
      if (slots['M3a'] == slots['M3b']) return '$teamName: ${"the doubles matchup needs two different players.".tr}';
    } else {
      final picked = ['A', 'B', 'C'].map((k) => slots[k]).whereType<String>().toList();
      if (picked.toSet().length != picked.length) return '$teamName: ${"each position needs a different player.".tr}';
      if (slots.containsKey('D1') && slots['D1'] == slots['D2']) {
        return '$teamName: ${"the doubles pair needs two different players.".tr}';
      }
    }
    return null;
  }

  Future<void> _submitLineups(Map? toss) async {
    final err = _validateSlots(_team1Name, _slots1) ?? _validateSlots(_team2Name, _slots2);
    if (err != null) {
      _snack(err, error: true);
      return;
    }

    Map<String, dynamic> resolve(Map<String, dynamic> team, Map<String, String?> slots) => {
          for (final e in slots.entries)
            if (e.value != null) e.key: _playerByUid(team, e.value),
        };
    final l1 = resolve(widget.team1, _slots1);
    final l2 = resolve(widget.team2, _slots2);

    final rubbers = _isWC
        ? _wcRubbers(l1, l2, toss?['choice'] == 'men')
        : _isMltt
            ? _mlttRubbers(l1, l2)
            : _abcRubbers(l1, l2);

    setState(() => _busy = true);
    try {
      await _ref.set({
        'system': widget.system,
        'team1': {'uid': widget.team1['uid'], 'name': _team1Name},
        'team2': {'uid': widget.team2['uid'], 'name': _team2Name},
        'lineup1': l1,
        'lineup2': l2,
        'rubbers': rubbers,
        'score1': 0,
        'score2': 0,
        'winner': 0,
        'phase': 'playing',
        'recorded': false,
        'startedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Order of play
  // ---------------------------------------------------------------------------

  static String _n(Map? p) => (p?['username'] ?? '?').toString();

  Map<String, dynamic> _rubber(int num, String event, List<Map?> s1, List<Map?> s2, {String? label, String? note}) => {
        'num': num,
        'event': event,
        'doubles': s1.length > 1,
        'side1': s1.map(_n).toList(),
        'side2': s2.map(_n).toList(),
        'label': label,
        'note': note,
        'games': <Map<String, int>>[],
        'winner': 0,
        'status': 'pending',
      };

  List<Map<String, dynamic>> _abcRubbers(Map l1, Map l2) {
    final a = l1['A'], b = l1['B'], c = l1['C'] ?? l1['A'];
    final x = l2['A'], y = l2['B'], z = l2['C'] ?? l2['A'];
    final s = widget.system;

    if (s == kFiveSingles) {
      return [
        _rubber(1, 'Singles', [a], [x], label: 'A vs X'),
        _rubber(2, 'Singles', [b], [y], label: 'B vs Y'),
        _rubber(3, 'Singles', [c], [z], label: 'C vs Z'),
        _rubber(4, 'Singles', [a], [y], label: 'A vs Y'),
        _rubber(5, 'Singles', [b], [x], label: 'B vs X'),
      ];
    }
    if (s == kFourSinglesOneDoubles) {
      // 3-player teams use the Olympic order; 2-player teams the Corbillon order.
      final bothHaveC = l1['C'] != null && l2['C'] != null;
      if (bothHaveC) {
        return [
          _rubber(1, 'Doubles', [b, c], [y, z], label: 'B & C vs Y & Z'),
          _rubber(2, 'Singles', [a], [x], label: 'A vs X'),
          _rubber(3, 'Singles', [c], [z], label: 'C vs Z'),
          _rubber(4, 'Singles', [a], [y], label: 'A vs Y'),
          _rubber(5, 'Singles', [b], [x], label: 'B vs X'),
        ];
      }
      return [
        _rubber(1, 'Singles', [a], [x], label: 'A vs X'),
        _rubber(2, 'Singles', [b], [y], label: 'B vs Y'),
        _rubber(3, 'Doubles', [a, b], [x, y], label: 'A & B vs X & Y'),
        _rubber(4, 'Singles', [a], [y], label: 'A vs Y'),
        _rubber(5, 'Singles', [b], [x], label: 'B vs X'),
      ];
    }
    if (s == kSixSinglesOneDoubles) {
      return [
        _rubber(1, 'Singles', [a], [x], label: 'A vs X'),
        _rubber(2, 'Singles', [b], [y], label: 'B vs Y'),
        _rubber(3, 'Singles', [c], [z], label: 'C vs Z'),
        _rubber(4, 'Doubles', [l1['D1'], l1['D2']], [l2['D1'], l2['D2']], label: 'Doubles'),
        _rubber(5, 'Singles', [a], [y], label: 'A vs Y'),
        _rubber(6, 'Singles', [b], [z], label: 'B vs Z'),
        _rubber(7, 'Singles', [c], [x], label: 'C vs X', note: 'Decider if tied 3–3'),
      ];
    }
    if (s == kNineSingles) {
      return [
        _rubber(1, 'Singles', [a], [x], label: 'A vs X'),
        _rubber(2, 'Singles', [b], [y], label: 'B vs Y'),
        _rubber(3, 'Singles', [c], [z], label: 'C vs Z'),
        _rubber(4, 'Singles', [b], [x], label: 'B vs X'),
        _rubber(5, 'Singles', [a], [z], label: 'A vs Z'),
        _rubber(6, 'Singles', [c], [y], label: 'C vs Y'),
        _rubber(7, 'Singles', [b], [z], label: 'B vs Z'),
        _rubber(8, 'Singles', [c], [x], label: 'C vs X'),
        _rubber(9, 'Singles', [a], [y], label: 'A vs Y', note: 'Decider if tied 4–4'),
      ];
    }

    if (s == kIttfChampionships || s.startsWith('Swaythling')) {
      final champ = s == kIttfChampionships;
      return [
        _rubber(1, 'Singles', [a], [x], label: 'A vs X',
            note: champ ? 'Players A and B play up to two singles matches each; C plays once' : null),
        _rubber(2, 'Singles', [b], [y], label: 'B vs Y', note: champ ? 'Standard order under ITTF Regulation 3.7.6' : null),
        _rubber(3, 'Singles', [c], [z], label: 'C vs Z'),
        _rubber(4, 'Singles', [a], [y], label: 'A vs Y', note: champ ? 'Played only if the tie is not yet decided at 3–0' : null),
        _rubber(5, 'Singles', [b], [x], label: 'B vs X', note: champ ? 'Decider if tied 2–2' : null),
      ];
    }
    if (s.startsWith('Olympic')) {
      return [
        _rubber(1, 'Doubles', [b, c], [y, z], label: 'B & C vs Y & Z'),
        _rubber(2, 'Singles', [a], [x], label: 'A vs X'),
        _rubber(3, 'Singles', [c], [z], label: 'C vs Z'),
        _rubber(4, 'Singles', [a], [y], label: 'A vs Y'),
        _rubber(5, 'Singles', [b], [x], label: 'B vs X'),
      ];
    }
    if (s.startsWith('Corbillon')) {
      return [
        _rubber(1, 'Singles', [a], [x], label: 'A vs X'),
        _rubber(2, 'Singles', [b], [y], label: 'B vs Y'),
        _rubber(3, 'Doubles', [a, b], [x, y], label: 'Doubles'),
        _rubber(4, 'Singles', [a], [y], label: 'A vs Y'),
        _rubber(5, 'Singles', [b], [x], label: 'B vs X'),
      ];
    }
    // 3-Match Club System
    return [
      _rubber(1, 'Singles', [a], [x], label: 'A vs X'),
      _rubber(2, 'Singles', [b], [y], label: 'B vs Y'),
      _rubber(3, 'Doubles', [a, b], [x, y], label: 'A & B vs X & Y'),
    ];
  }

  List<Map<String, dynamic>> _mlttRubbers(Map l1, Map l2) {
    const stage = 'Stage One · 1 team point per game';
    final golden = _rubber(6, 'Golden Game', const [], const [],
        note: 'Stage Two · rotating players, first to 21 → 6 team points')
      ..['golden'] = true
      ..['doubles'] = false
      ..['side1'] = ['$_team1Name (rotation)']
      ..['side2'] = ['$_team2Name (rotation)'];
    return [
      _rubber(1, 'Singles', [l1['M1']], [l2['M1']], label: 'Matchup 1', note: stage),
      _rubber(2, 'Singles', [l1['M2']], [l2['M2']], label: 'Matchup 2', note: stage),
      _rubber(3, 'Doubles', [l1['M3a'], l1['M3b']], [l2['M3a'], l2['M3b']], label: 'Matchup 3', note: stage),
      _rubber(4, 'Singles', [l1['M4']], [l2['M4']], label: 'Matchup 4', note: stage),
      _rubber(5, 'Singles', [l1['M5']], [l2['M5']], label: 'Matchup 5', note: stage),
      golden,
    ];
  }

  List<Map<String, dynamic>> _wcRubbers(Map l1, Map l2, bool menFirst) {
    final xd = _rubber(1, 'Mixed Doubles', [l1['XD_M'], l1['XD_F']], [l2['XD_M'], l2['XD_F']]);
    Map<String, dynamic> ws(int n) => _rubber(n, "Women's Singles", [l1['WS']], [l2['WS']]);
    Map<String, dynamic> ms(int n) => _rubber(n, "Men's Singles", [l1['MS']], [l2['MS']]);
    Map<String, dynamic> wd(int n) => _rubber(n, "Women's Doubles", [l1['WD1'], l1['WD2']], [l2['WD1'], l2['WD2']]);
    Map<String, dynamic> md(int n) => _rubber(n, "Men's Doubles", [l1['MD1'], l1['MD2']], [l2['MD1'], l2['MD2']]);
    return menFirst ? [xd, ms(2), ws(3), md(4), wd(5)] : [xd, ws(2), ms(3), wd(4), md(5)];
  }

  // ===========================================================================
  // Dashboard
  // ===========================================================================

  Widget _buildDashboard(Map<String, dynamic> data) {
    final rubbers = List<Map<String, dynamic>>.from(
        (data['rubbers'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
    final bool completed = data['phase'] == 'completed';
    final int nextIdx = rubbers.indexWhere((r) => r['status'] == 'pending');
    final bool hasDone = rubbers.any((r) => r['status'] == 'done');
    final Map? toss = data['toss'] as Map?;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_isWC && toss != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(children: [
            const Icon(Icons.toll_rounded, size: 18, color: Colors.amber),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '${toss['winner'] == 1 ? _team1Name : _team2Name} ${"won the toss".tr} · ${toss['choice'] == 'women' ? "Women's first".tr : "Men's first".tr}',
                style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor),
              ),
            ),
          ]),
        ),
      Row(children: [
        Text('Order of Play'.tr, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const Spacer(),
        if (_canManage && !completed && hasDone)
          TextButton.icon(
            icon: const Icon(Icons.undo_rounded, size: 18),
            label: Text('Undo last'.tr),
            onPressed: _busy ? null : () => _undoLast(rubbers),
          ),
      ]),
      const SizedBox(height: 8),
      ...List.generate(rubbers.length, (i) => _rubberCard(rubbers, i, isNext: i == nextIdx && !completed)),
      if (completed && data['recorded'] == true)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Result saved to the bracket.'.tr,
              textAlign: TextAlign.center, style: const TextStyle(color: Colors.green, fontWeight: FontWeight.w600)),
        ),
      if (completed && data['recorded'] != true && _canManage)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: FilledButton.icon(
            icon: const Icon(Icons.cloud_upload_rounded),
            label: Text('Save result to bracket'.tr),
            onPressed: _busy ? null : () => _recordToBracket(data),
          ),
        ),
    ]);
  }

  Widget _rubberCard(List<Map<String, dynamic>> rubbers, int i, {required bool isNext}) {
    final r = rubbers[i];
    final String status = r['status'] ?? 'pending';
    final int winner = (r['winner'] as num?)?.toInt() ?? 0;
    final games = List<Map>.from(r['games'] as List? ?? []);
    final side1 = List<String>.from(r['side1'] as List? ?? []).join(' & ');
    final side2 = List<String>.from(r['side2'] as List? ?? []).join(' & ');
    final accent = Theme.of(context).colorScheme.primary;
    final hint = Theme.of(context).hintColor;

    Color badgeColor = status == 'done' ? Colors.green : (status == 'not_needed' ? Colors.grey : (isNext ? accent : hint));

    String gamesText = games.map((g) => '${g['a']}-${g['b']}').join(', ');
    int g1 = games.where((g) => (g['a'] as num) > (g['b'] as num)).length;
    int g2 = games.length - g1;

    Widget trailing;
    if (status == 'done') {
      trailing = Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text('$g1–$g2', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
        if (winner != 0)
          Text(winner == 1 ? _team1Name : _team2Name,
              style: const TextStyle(color: Colors.green, fontSize: 11, fontWeight: FontWeight.w700)),
      ]);
    } else if (status == 'not_needed') {
      trailing = Text('Not needed'.tr, style: TextStyle(color: hint, fontSize: 12));
    } else if (isNext && _canManage) {
      trailing = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
        FilledButton(
          style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: _busy ? null : () => _enterResult(rubbers, i),
          child: Text('Enter result'.tr),
        ),
        TextButton.icon(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          icon: const Icon(Icons.sports_tennis, size: 16),
          label: Text('Score live'.tr),
          // The Golden Game is one race to 21 with rotating players — enter it directly.
          onPressed: _busy || r['golden'] == true ? null : () => _playLive(rubbers, i),
        ),
      ]);
    } else {
      trailing = Text(isNext ? 'Up next'.tr : 'Waiting'.tr, style: TextStyle(color: hint, fontSize: 12));
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: badgeColor.withValues(alpha: 0.15),
            child: Text(r['golden'] == true ? 'GG' : 'M${r['num']}',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: badgeColor)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                [r['event'], r['label']].whereType<String>().where((s) => s.isNotEmpty).toSet().join(' · '),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: hint),
              ),
              const SizedBox(height: 2),
              Text(side1,
                  style: TextStyle(fontWeight: FontWeight.w700, color: winner == 1 ? Colors.green : null)),
              Text(side2,
                  style: TextStyle(fontWeight: FontWeight.w700, color: winner == 2 ? Colors.green : null)),
              if (gamesText.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('${"Games".tr}: $gamesText', style: TextStyle(fontSize: 12, color: hint)),
                ),
              if (r['note'] != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text((r['note'] as String).tr, style: TextStyle(fontSize: 11.5, color: hint, fontStyle: FontStyle.italic)),
                ),
            ]),
          ),
          const SizedBox(width: 8),
          trailing,
        ]),
      ),
    );
  }

  // ===========================================================================
  // Scoring
  // ===========================================================================

  /// Team points a rubber's games are worth: the MLTT Golden Game is worth 6, any other game 1.
  int _pointsPerGame(Map r) => r['golden'] == true ? kMlttGoldenGamePoints : 1;

  /// Current team totals (match wins for A/B/C, games for Mixed World Cup, team points for
  /// MLTT), excluding rubber [skip].
  (int, int) _totals(List<Map<String, dynamic>> rubbers, {int? skip}) {
    int t1 = 0, t2 = 0;
    for (int i = 0; i < rubbers.length; i++) {
      if (i == skip || rubbers[i]['status'] != 'done') continue;
      if (_countsGames) {
        final pts = _pointsPerGame(rubbers[i]);
        for (final g in List<Map>.from(rubbers[i]['games'] as List? ?? [])) {
          if ((g['a'] as num) > (g['b'] as num)) {
            t1 += pts;
          } else {
            t2 += pts;
          }
        }
      } else {
        final w = (rubbers[i]['winner'] as num?)?.toInt() ?? 0;
        if (w == 1) t1++;
        if (w == 2) t2++;
      }
    }
    return (t1, t2);
  }

  String? _validateGame(int a, int b, int n, {bool golden = false}) {
    if (golden) {
      if (max(a, b) != kMlttGoldenGameTo || min(a, b) >= kMlttGoldenGameTo) {
        return '${"Golden Game".tr} ($a-$b): ${"the first team to 21 points wins.".tr}';
      }
      return null;
    }
    if (_isMltt) {
      // Golden Point: at 10–10 the next point wins, so the winner always has exactly 11.
      if (max(a, b) != 11 || min(a, b) > 10) {
        return '${"Game".tr} $n ($a-$b): ${"MLTT games end at 11 (Golden Point at 10–10).".tr}';
      }
      return null;
    }
    if (a < 11 && b < 11) return '${"Game".tr} $n ($a-$b): ${"a game must reach 11 points.".tr}';
    final diff = (a - b).abs();
    if (diff < 2) return '${"Game".tr} $n ($a-$b): ${"must win by 2 points.".tr}';
    if (max(a, b) > 11 && diff != 2) return '${"Game".tr} $n ($a-$b): ${"invalid deuce score.".tr}';
    return null;
  }

  Future<void> _enterResult(List<Map<String, dynamic>> rubbers, int i, {List<(int, int)> prefill = const []}) async {
    final r = rubbers[i];
    final bool golden = r['golden'] == true;
    final maxGames = golden ? 1 : (_countsGames ? 3 : 5);
    final c1 = List.generate(maxGames, (k) => TextEditingController(text: k < prefill.length ? '${prefill[k].$1}' : ''));
    final c2 = List.generate(maxGames, (k) => TextEditingController(text: k < prefill.length ? '${prefill[k].$2}' : ''));
    final side1 = List<String>.from(r['side1'] as List? ?? []).join(' & ');
    final side2 = List<String>.from(r['side2'] as List? ?? []).join(' & ');

    final saved = await showDialog<List<(int, int)>>(
      context: context,
      builder: (ctx) {
        String? error;
        return StatefulBuilder(builder: (ctx, setD) {
          return AlertDialog(
            title: Text('${"Match".tr} ${r['num']} · ${(r['event'] as String).tr}'),
            content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(
                    (golden
                            ? 'Enter the Golden Game score — first team to 21 points earns 6 team points.'
                            : _isMltt
                                ? 'Enter all 3 games (each worth 1 team point). Games end at 11 — Golden Point at 10–10.'
                                : _isWC
                                    ? 'Enter all 3 games (play stops early only if a team reaches 8 games).'
                                    : 'Best of 5 games — first to 3. Games to 11, win by 2.')
                        .tr,
                    style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).hintColor),
                  ),
                  const SizedBox(height: 12),
                  Row(children: [
                    const SizedBox(width: 58),
                    Expanded(child: Text(side1, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
                    const SizedBox(width: 8),
                    Expanded(child: Text(side2, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
                  ]),
                  const SizedBox(height: 6),
                  ...List.generate(maxGames, (k) {
                    InputDecoration dec() => const InputDecoration(isDense: true, border: OutlineInputBorder());
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(children: [
                        SizedBox(width: 58, child: Text('${"Game".tr} ${k + 1}', style: const TextStyle(fontSize: 12.5))),
                        Expanded(
                          child: TextField(
                            controller: c1[k],
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            decoration: dec(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: c2[k],
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            decoration: dec(),
                          ),
                        ),
                      ]),
                    );
                  }),
                  if (error != null) Text(error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12.5)),
                ]),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Cancel'.tr)),
              FilledButton(
                onPressed: () {
                  final games = <(int, int)>[];
                  bool gap = false;
                  for (int k = 0; k < maxGames; k++) {
                    final a = int.tryParse(c1[k].text.trim());
                    final b = int.tryParse(c2[k].text.trim());
                    if (a == null && b == null) {
                      gap = true;
                      continue;
                    }
                    if (a == null || b == null) {
                      setD(() => error = '${"Game".tr} ${k + 1} ${"is incomplete.".tr}');
                      return;
                    }
                    if (gap) {
                      setD(() => error = 'Enter games in order without gaps.'.tr);
                      return;
                    }
                    final e = _validateGame(a, b, k + 1, golden: golden);
                    if (e != null) {
                      setD(() => error = e);
                      return;
                    }
                    games.add((a, b));
                  }
                  final e = _validateRubber(rubbers, i, games);
                  if (e != null) {
                    setD(() => error = e);
                    return;
                  }
                  Navigator.pop(ctx, games);
                },
                child: Text('Save'.tr),
              ),
            ],
          );
        });
      },
    );

    for (final c in [...c1, ...c2]) {
      c.dispose();
    }
    if (saved == null) return;
    await _saveRubber(rubbers, i, saved);
  }

  String? _validateRubber(List<Map<String, dynamic>> rubbers, int i, List<(int, int)> games) {
    if (games.isEmpty) return 'Enter at least one game.'.tr;

    if (_countsGames) {
      final pts = _pointsPerGame(rubbers[i]);
      final required = rubbers[i]['golden'] == true ? 1 : 3;
      final unit = _isMltt ? 'team points' : 'games';
      var (t1, t2) = _totals(rubbers, skip: i);
      for (int k = 0; k < games.length; k++) {
        if (games[k].$1 > games[k].$2) {
          t1 += pts;
        } else {
          t2 += pts;
        }
        final reached = t1 >= _target || t2 >= _target;
        if (reached && k < games.length - 1) {
          return '${"The tie is decided as soon as a team reaches".tr} $_target ${unit.tr} — ${"remove the extra games.".tr}';
        }
        if (!reached && k == games.length - 1 && games.length < required) {
          return '${"All 3 games must be played unless a team reaches".tr} $_target ${unit.tr}.';
        }
      }
      return null;
    }

    // Best of 5: stop exactly when someone reaches 3.
    int w1 = 0, w2 = 0;
    for (int k = 0; k < games.length; k++) {
      if (w1 == 3 || w2 == 3) return 'The match was already decided — remove the extra games.'.tr;
      if (games[k].$1 > games[k].$2) {
        w1++;
      } else {
        w2++;
      }
    }
    if (w1 < 3 && w2 < 3) return 'Best of 5: one side must win 3 games.'.tr;
    return null;
  }

  Future<void> _saveRubber(List<Map<String, dynamic>> rubbers, int i, List<(int, int)> games) async {
    final updated = rubbers.map((r) => Map<String, dynamic>.from(r)).toList();
    final g1 = games.where((g) => g.$1 > g.$2).length;
    final g2 = games.length - g1;
    updated[i]['games'] = games.map((g) => {'a': g.$1, 'b': g.$2}).toList();
    updated[i]['winner'] = g1 > g2 ? 1 : (g2 > g1 ? 2 : 0);
    updated[i]['status'] = 'done';

    final patch = _recompute(updated);
    setState(() => _busy = true);
    try {
      await _ref.update(patch);
      HapticFeedback.mediumImpact();
      if (patch['phase'] == 'completed') {
        final snap = await _ref.get();
        await _recordToBracket(snap.data() ?? {});
      }
    } catch (e) {
      _snack('$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Totals, winner and "not needed" flags after any change.
  Map<String, dynamic> _recompute(List<Map<String, dynamic>> rubbers) {
    for (final r in rubbers) {
      if (r['status'] == 'not_needed') r['status'] = 'pending';
    }
    final (t1, t2) = _totals(rubbers);
    final target = _target;
    final winner = t1 >= target ? 1 : (t2 >= target ? 2 : 0);
    if (winner != 0) {
      for (final r in rubbers) {
        if (r['status'] == 'pending') r['status'] = 'not_needed';
      }
    }
    return {
      'rubbers': rubbers,
      'score1': t1,
      'score2': t2,
      'winner': winner,
      'phase': winner != 0 ? 'completed' : 'playing',
    };
  }

  Future<void> _undoLast(List<Map<String, dynamic>> rubbers) async {
    final idx = rubbers.lastIndexWhere((r) => r['status'] == 'done');
    if (idx == -1) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Undo last result?'.tr),
        content: Text('${"Match".tr} ${rubbers[idx]['num']} ${"will be cleared so it can be re-entered.".tr}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Undo'.tr)),
        ],
      ),
    );
    if (ok != true) return;
    final updated = rubbers.map((r) => Map<String, dynamic>.from(r)).toList();
    updated[idx]['games'] = [];
    updated[idx]['winner'] = 0;
    updated[idx]['status'] = 'pending';
    await _ref.update(_recompute(updated));
  }

  /// Writes the tie result to the bracket match (advances the winning team). Runs once.
  Future<void> _recordToBracket(Map<String, dynamic> data) async {
    if (data['recorded'] == true) return;
    final int winner = (data['winner'] as num?)?.toInt() ?? 0;
    if (winner == 0) return;
    final s1 = (data['score1'] as num?)?.toInt() ?? 0;
    final s2 = (data['score2'] as num?)?.toInt() ?? 0;
    final winTeam = winner == 1 ? widget.team1 : widget.team2;
    final loseTeam = winner == 1 ? widget.team2 : widget.team1;
    final scoreText = _isWC
        ? '$s1-$s2 ${"games".tr}'
        : _isMltt
            ? '$s1-$s2 ${"team points".tr}'
            : '$s1-$s2';

    try {
      await AuthService().recordTournamentMatchResult(
        clubId: widget.clubId,
        tournamentId: widget.tournamentId,
        matchId: widget.matchId,
        winnerUid: winTeam['uid'] as String,
        loserUid: loseTeam['uid'] as String,
        winnerDisplayName: winTeam['username'] as String?,
        loserDisplayName: loseTeam['username'] as String?,
        scoreText: scoreText,
        rankingCategory: 'points_open_teams',
      );
      await _ref.update({'recorded': true, 'completedAt': FieldValue.serverTimestamp()});
      _snack('${winTeam['username']} ${"win the tie".tr} ($scoreText)!');
    } catch (e) {
      _snack('${"Could not save to bracket".tr}: $e', error: true);
    }
  }

  // ===========================================================================
  // Live scoring
  // ===========================================================================

  Future<void> _playLive(List<Map<String, dynamic>> rubbers, int i) async {
    final r = rubbers[i];
    final s1 = List<String>.from(r['side1'] as List? ?? []);
    final s2 = List<String>.from(r['side2'] as List? ?? []);
    final doubles = r['doubles'] == true;

    final p1 = s1.first;
    final p2 = doubles ? s1.last : s2.first;
    final p3 = doubles ? s2.first : '';
    final p4 = doubles ? s2.last : '';

    if (_isWC) {
      _snack('Mixed Team World Cup: stop after 3 games, then confirm the scores.'.tr);
    } else if (_isMltt) {
      _snack('MLTT: play 3 games, then confirm. At 10–10 the next point wins (Golden Point) — adjust the score if the scoreboard went to deuce.'.tr);
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TableTennisMatch(
          // Doubles: team 1 = p1 & p2, team 2 = p3 & p4 (scoreboard convention)
          p1Name: p1,
          p2Name: p2,
          p3Name: p3,
          p4Name: p4,
          isDoubles: doubles,
          setsToWin: 3,
        ),
      ),
    );
    if (!mounted) return;

    // Pick up the games from the local scoreboard save so the organizer only has to confirm.
    final prefill = <(int, int)>[];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('active_tt_match');
      if (raw != null) {
        final saved = jsonDecode(raw) as Map<String, dynamic>;
        if (saved['p1Name'] == p1 && saved['p2Name'] == p2) {
          for (final s in (saved['setSummaries'] as List? ?? [])) {
            final m = s as Map;
            prefill.add(((m['p1Score'] as num).toInt(), (m['p2Score'] as num).toInt()));
          }
        }
      }
    } catch (_) {}

    final limit = _countsGames ? 3 : 5;
    await _enterResult(rubbers, i, prefill: prefill.take(limit).toList());
  }
}
