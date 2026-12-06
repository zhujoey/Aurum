import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'package:aurum/language_service.dart';
import 'package:aurum/ui_helpers.dart';

/// Quick Play: the fastest way to keep score. No account needed, no cloud, no dialogs —
/// pick a sport, tap names from the team roster, tap your side of the screen to score.

const Color _kBlue = Color(0xFF2563EB);
const Color _kOrange = Color(0xFFF97316);

const _prefSport = 'quickplay_sport';
const _prefDoubles = 'quickplay_doubles';
const _prefNames = 'quickplay_names'; // [blue1, orange1, blue2, orange2]
const _prefTarget = 'quickplay_target';
const _prefGames = 'quickplay_games_to_win';
const _prefRoster = 'quickplay_roster';

// =============================================================================
// Sports & rules
// =============================================================================

enum QuickSport { tableTennis, badminton, pickleball, tennis }

extension QuickSportRules on QuickSport {
  String get label => switch (this) {
        QuickSport.tableTennis => 'Table Tennis',
        QuickSport.badminton => 'Badminton',
        QuickSport.pickleball => 'Pickleball',
        QuickSport.tennis => 'Tennis',
      };

  bool get isTennis => this == QuickSport.tennis;
  bool get isBadminton => this == QuickSport.badminton;

  /// Points per game (rally sports) or games per set (tennis).
  List<int> get targetOptions => switch (this) {
        QuickSport.tableTennis => const [11, 21],
        QuickSport.badminton => const [21, 11],
        QuickSport.pickleball => const [11, 15, 21],
        QuickSport.tennis => const [6, 4],
      };

  int get defaultTarget => targetOptions.first;

  String get targetLabel => isTennis ? 'Games per set' : 'Points per game';

  String targetText(int t) => isTennis ? (t == 4 ? '4 (short sets)' : '6 games') : '$t';

  /// Hard cap where the next point wins (badminton 30 / 15). Null = no cap.
  int? cap(int target) => isBadminton ? (target >= 21 ? 30 : 15) : null;

  /// Badminton & rally-scored pickleball: whoever wins the rally serves next.
  bool get winnerServes => isBadminton || this == QuickSport.pickleball;

  String get rulesHint => switch (this) {
        QuickSport.tableTennis => 'Win by 2. Serve switches every 2 points (every 5 when playing to 21), every point at deuce.',
        QuickSport.badminton =>
          'Rally scoring, win by 2 (capped at 30). Shows who serves from which court, the interval at 11, and the end change in the deciding game.',
        QuickSport.pickleball => 'Rally scoring (every rally scores), win by 2. The rally winner serves.',
        QuickSport.tennis => '15 · 30 · 40 · deuce · advantage. Sets go to a tiebreak (first to 7) when tied.',
      };
}

// =============================================================================
// Setup
// =============================================================================

class QuickPlaySetupPage extends StatefulWidget {
  const QuickPlaySetupPage({super.key});

  @override
  State<QuickPlaySetupPage> createState() => _QuickPlaySetupPageState();
}

class _QuickPlaySetupPageState extends State<QuickPlaySetupPage> {
  static const _defaults = ['Player 1', 'Player 2', 'Player 3', 'Player 4'];

  // Index: 0 = blue 1, 1 = orange 1, 2 = blue 2, 3 = orange 2
  final List<TextEditingController> _names = List.generate(4, (i) => TextEditingController(text: _defaults[i]));
  final List<FocusNode> _focus = List.generate(4, (_) => FocusNode());
  int _lastFocused = 0;

  QuickSport _sport = QuickSport.tableTennis;
  bool _doubles = false;
  int _target = 11;
  int _gamesToWin = 2; // best of 3
  List<String> _roster = [];

  @override
  void initState() {
    super.initState();
    for (int i = 0; i < 4; i++) {
      _focus[i].addListener(() {
        if (_focus[i].hasFocus) _lastFocused = i;
      });
    }
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      setState(() {
        final sportIdx = prefs.getInt(_prefSport) ?? 0;
        _sport = QuickSport.values[sportIdx.clamp(0, QuickSport.values.length - 1)];
        _doubles = prefs.getBool(_prefDoubles) ?? false;
        final saved = prefs.getStringList(_prefNames) ?? const [];
        for (int i = 0; i < 4 && i < saved.length; i++) {
          _names[i].text = saved[i];
        }
        final t = prefs.getInt(_prefTarget) ?? _sport.defaultTarget;
        _target = _sport.targetOptions.contains(t) ? t : _sport.defaultTarget;
        _gamesToWin = prefs.getInt(_prefGames) ?? _gamesToWin;
        _roster = prefs.getStringList(_prefRoster) ?? [];
      });
    });
  }

  @override
  void dispose() {
    for (final c in _names) {
      c.dispose();
    }
    for (final f in _focus) {
      f.dispose();
    }
    super.dispose();
  }

  List<int> get _activeFields => _doubles ? const [0, 2, 1, 3] : const [0, 1];

  void _selectSport(QuickSport s) {
    if (s == _sport) return;
    UIHelpers.hapticTick();
    setState(() {
      _sport = s;
      if (!s.targetOptions.contains(_target)) _target = s.defaultTarget;
    });
  }

  /// Tapping a roster name fills the field the user last touched, or else the next
  /// field that still has a default/empty name.
  void _useRosterName(String name) {
    UIHelpers.hapticTick();
    int target = _lastFocused;
    final focusedHasRealName = _focus.any((f) => f.hasFocus);
    if (!focusedHasRealName || !_activeFields.contains(target)) {
      target = _activeFields.firstWhere(
        (i) => _names[i].text.trim().isEmpty || _defaults.contains(_names[i].text.trim()),
        orElse: () => _activeFields.contains(_lastFocused) ? _lastFocused : _activeFields.first,
      );
    }
    setState(() {
      _names[target].text = name;
      // Advance to the next field so names can be tapped in one after another.
      final pos = _activeFields.indexOf(target);
      _lastFocused = _activeFields[(pos + 1) % _activeFields.length];
    });
    FocusScope.of(context).unfocus();
  }

  Future<void> _saveRoster() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefRoster, _roster);
  }

  Future<void> _addToRoster() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Add player'.tr),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(hintText: 'Name'.tr),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Cancel'.tr)),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: Text('Add'.tr)),
        ],
      ),
    );
    controller.dispose();
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || _roster.contains(trimmed)) return;
    setState(() => _roster = [..._roster, trimmed]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())));
    _saveRoster();
  }

  Future<void> _removeFromRoster(String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove from roster?'.tr),
        content: Text(name),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Remove'.tr)),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _roster = _roster.where((n) => n != name).toList());
    _saveRoster();
  }

  Future<void> _play() async {
    final names = List.generate(4, (i) => _names[i].text.trim().isEmpty ? _defaults[i] : _names[i].text.trim());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefSport, _sport.index);
    await prefs.setBool(_prefDoubles, _doubles);
    await prefs.setStringList(_prefNames, names);
    await prefs.setInt(_prefTarget, _target);
    await prefs.setInt(_prefGames, _gamesToWin);

    // Anyone who plays is added to the roster automatically.
    final used = _activeFields.map((i) => names[i]).where((n) => !_defaults.contains(n));
    final updated = {..._roster, ...used}.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (updated.length != _roster.length) {
      _roster = updated;
      await _saveRoster();
    }

    if (!mounted) return;
    UIHelpers.hapticDoublePulse();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => QuickPlayScoreboard(
          sport: _sport,
          teamA: _doubles ? [names[0], names[2]] : [names[0]],
          teamB: _doubles ? [names[1], names[3]] : [names[1]],
          target: _target,
          gamesToWin: _gamesToWin,
        ),
      ),
    ).then((_) {
      if (mounted) setState(() {}); // refresh roster chips
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hint = isDark ? Colors.white54 : Colors.black54;
    final unit = _sport.isTennis ? 'set' : 'game';

    return Scaffold(
      appBar: AppBar(title: Text('Quick Play'.tr)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              children: [
                Text('Tap a side to score.\nThat\'s it.'.tr,
                    style: const TextStyle(fontSize: 28, height: 1.15, fontWeight: FontWeight.w900, letterSpacing: -0.6)),
                const SizedBox(height: 6),
                Text('No account needed. Tap names from the roster or type them in.'.tr, style: TextStyle(color: hint)),
                const SizedBox(height: 22),
                _label('Sport'),
                _sportPicker(isDark),
                const SizedBox(height: 6),
                Text(_sport.rulesHint.tr, style: TextStyle(color: hint, fontSize: 12.5, height: 1.35)),
                const SizedBox(height: 18),
                _choices<bool>(
                  value: _doubles,
                  options: {false: 'Singles'.tr, true: 'Doubles'.tr},
                  onChanged: (v) => setState(() => _doubles = v),
                ),
                const SizedBox(height: 18),
                ..._nameSection(),
                const SizedBox(height: 14),
                _rosterSection(hint),
                const SizedBox(height: 22),
                _label(_sport.targetLabel),
                _choices<int>(
                  value: _target,
                  options: {for (final t in _sport.targetOptions) t: _sport.targetText(t).tr},
                  onChanged: (v) => setState(() => _target = v),
                ),
                const SizedBox(height: 18),
                _label('Match length'),
                _choices<int>(
                  value: _gamesToWin,
                  options: {1: '1 $unit'.tr, 2: 'Best of 3'.tr, 3: 'Best of 5'.tr},
                  onChanged: (v) => setState(() => _gamesToWin = v),
                ),
                const SizedBox(height: 32),
                SizedBox(
                  height: 60,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                    onPressed: _play,
                    icon: const Icon(Icons.play_arrow_rounded, size: 30),
                    label: Text('Play'.tr, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _nameSection() {
    void swapTeams() => setState(() {
          for (final pair in [(0, 1), (2, 3)]) {
            final t = _names[pair.$1].text;
            _names[pair.$1].text = _names[pair.$2].text;
            _names[pair.$2].text = t;
          }
        });

    if (!_doubles) {
      return [
        _nameField(0, _kBlue),
        Center(child: IconButton(tooltip: 'Swap'.tr, icon: const Icon(Icons.swap_vert_rounded), onPressed: swapTeams)),
        _nameField(1, _kOrange),
      ];
    }
    return [
      _teamLabel('Blue team', _kBlue),
      _nameField(0, _kBlue),
      const SizedBox(height: 8),
      _nameField(2, _kBlue),
      Center(child: IconButton(tooltip: 'Swap teams'.tr, icon: const Icon(Icons.swap_vert_rounded), onPressed: swapTeams)),
      _teamLabel('Orange team', _kOrange),
      _nameField(1, _kOrange),
      const SizedBox(height: 8),
      _nameField(3, _kOrange),
    ];
  }

  Widget _teamLabel(String text, Color color) => Padding(
        padding: const EdgeInsets.only(bottom: 6, left: 4),
        child: Text(text.tr, style: TextStyle(fontWeight: FontWeight.w800, color: color)),
      );

  Widget _rosterSection(Color hint) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Text('Team roster'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _roster.isEmpty ? '' : 'Tap to fill · hold to remove'.tr,
              style: TextStyle(color: hint, fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ..._roster.map((n) => GestureDetector(
                  onLongPress: () => _removeFromRoster(n),
                  child: ActionChip(
                    label: Text(n),
                    onPressed: () => _useRosterName(n),
                  ),
                )),
            ActionChip(
              avatar: const Icon(Icons.person_add_alt_1_rounded, size: 18),
              label: Text(_roster.isEmpty ? 'Add your team' .tr : 'Add'.tr),
              onPressed: _addToRoster,
            ),
          ],
        ),
      ],
    );
  }

  Widget _sportPicker(bool isDark) {
    final accent = Theme.of(context).colorScheme.primary;
    return Row(
      children: QuickSport.values.map((s) {
        final selected = s == _sport;
        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: s == QuickSport.values.last ? 0 : 8),
            child: GestureDetector(
              onTap: () => _selectSport(s),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                decoration: BoxDecoration(
                  color: selected
                      ? accent.withValues(alpha: 0.18)
                      : (isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04)),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: selected ? accent : Colors.transparent, width: 1.6),
                ),
                child: Column(children: [
                  UIHelpers.getSportIconWidget(s.label, size: 28, color: selected ? accent : null),
                  const SizedBox(height: 6),
                  FittedBox(
                    child: Text(
                      s.label.tr,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                        color: selected ? accent : null,
                      ),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
      );

  Widget _nameField(int i, Color color) {
    final c = _names[i];
    return TextField(
      controller: c,
      focusNode: _focus[i],
      textCapitalization: TextCapitalization.words,
      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      onTap: () => c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length),
      decoration: InputDecoration(
        prefixIcon: Padding(
          padding: const EdgeInsets.all(14),
          child: CircleAvatar(radius: 8, backgroundColor: color),
        ),
        filled: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
      ),
    );
  }

  Widget _choices<T>({required T value, required Map<T, String> options, required ValueChanged<T> onChanged}) {
    return SegmentedButton<T>(
      showSelectedIcon: false,
      style: const ButtonStyle(
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 14)),
      ),
      segments: options.entries
          .map((e) => ButtonSegment<T>(
                value: e.key,
                label: Text(e.value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ))
          .toList(),
      selected: {value},
      onSelectionChanged: (s) {
        UIHelpers.hapticTick();
        onChanged(s.first);
      },
    );
  }
}

// =============================================================================
// Scoreboard state (snapshotted for undo)
// =============================================================================

class _QState {
  int a = 0, b = 0; // points in the current game (rally) / game (tennis) / tiebreak
  int ga = 0, gb = 0; // games won: in the match (rally) or in the current set (tennis)
  int sa = 0, sb = 0; // sets won (tennis)
  bool tiebreak = false;
  int server = 0; // rally (TT): first server of the game · tennis: server of current game
  int tbFirstServer = 0; // tennis: who served first in the tiebreak
  int rallyServer = 0; // badminton / pickleball: serving team
  int rightA = 0, rightB = 0; // badminton doubles: which teammate (0/1) stands in the right court
  bool intervalDone = false; // badminton: interval already taken this game
  bool showInterval = false;
  bool intervalEndChange = false;
  bool p1OnLeft = true;
  List<(int, int)> finished = []; // finished games (rally) or sets (tennis)
  int? breakWinner; // game/set just won, waiting for "next"
  int? matchWinner;

  _QState copy() => _QState()
    ..a = a
    ..b = b
    ..ga = ga
    ..gb = gb
    ..sa = sa
    ..sb = sb
    ..tiebreak = tiebreak
    ..server = server
    ..tbFirstServer = tbFirstServer
    ..rallyServer = rallyServer
    ..rightA = rightA
    ..rightB = rightB
    ..intervalDone = intervalDone
    ..showInterval = showInterval
    ..intervalEndChange = intervalEndChange
    ..p1OnLeft = p1OnLeft
    ..finished = List.of(finished)
    ..breakWinner = breakWinner
    ..matchWinner = matchWinner;
}

// =============================================================================
// Scoreboard
// =============================================================================

class QuickPlayScoreboard extends StatefulWidget {
  final QuickSport sport;

  /// One name for singles, two for doubles.
  final List<String> teamA;
  final List<String> teamB;

  /// Points per game (rally sports) or games per set (tennis).
  final int target;

  /// Games (rally) or sets (tennis) needed to win the match.
  final int gamesToWin;

  const QuickPlayScoreboard({
    super.key,
    required this.sport,
    required this.teamA,
    required this.teamB,
    required this.target,
    required this.gamesToWin,
  });

  @override
  State<QuickPlayScoreboard> createState() => _QuickPlayScoreboardState();
}

class _QuickPlayScoreboardState extends State<QuickPlayScoreboard> {
  _QState _s = _QState();
  final List<_QState> _history = [];

  Timer? _intervalTimer;
  int _intervalLeft = 0;

  QuickSport get _sport => widget.sport;
  bool get _doubles => widget.teamA.length > 1;
  bool get _paused => _s.breakWinner != null || _s.matchWinner != null || _s.showInterval;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable(); // keep the screen on while scoring
  }

  @override
  void dispose() {
    _intervalTimer?.cancel();
    WakelockPlus.disable();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Serve
  // ---------------------------------------------------------------------------

  /// Serving team (0 = blue, 1 = orange).
  int get _currentServer {
    final s = _s;
    if (_sport.isTennis) {
      if (!s.tiebreak) return s.server;
      final total = s.a + s.b;
      if (total == 0) return s.tbFirstServer;
      return ((total - 1) ~/ 2) % 2 == 0 ? 1 - s.tbFirstServer : s.tbFirstServer;
    }
    if (_sport.winnerServes) return s.rallyServer;

    // Table tennis
    final servesPerTurn = widget.target >= 21 ? 5 : 2;
    final total = s.a + s.b;
    final deuceAt = widget.target - 1;
    final int turn = (s.a >= deuceAt && s.b >= deuceAt)
        ? (deuceAt * 2) ~/ servesPerTurn + (total - deuceAt * 2)
        : total ~/ servesPerTurn;
    return (s.server + turn) % 2;
  }

  /// Badminton: the serving side serves from the right court on an even score, left on odd.
  bool get _serveFromRight => (_currentServer == 0 ? _s.a : _s.b).isEven;

  /// Badminton doubles: index of the serving player within the serving team.
  int get _serverIdx {
    final team = _currentServer;
    final right = team == 0 ? _s.rightA : _s.rightB;
    return _serveFromRight ? right : 1 - right;
  }

  /// Badminton doubles: the receiver stands diagonally — in the same-named court.
  int get _receiverIdx {
    final team = 1 - _currentServer;
    final right = team == 0 ? _s.rightA : _s.rightB;
    return _serveFromRight ? right : 1 - right;
  }

  // ---------------------------------------------------------------------------
  // Scoring
  // ---------------------------------------------------------------------------

  void _point(int p) {
    if (_paused) return;
    HapticFeedback.lightImpact();
    setState(() {
      _history.add(_s.copy());
      if (_sport.isTennis) {
        _tennisPoint(p);
      } else {
        _rallyPoint(p);
      }
    });
    if (_s.showInterval) _startIntervalTimer();
  }

  bool _rallyGameWon(int me, int them) {
    final cap = _sport.cap(widget.target);
    if (cap != null && me >= cap) return true;
    return me >= widget.target && me - them >= 2;
  }

  bool get _isDecidingGame => _s.ga == widget.gamesToWin - 1 && _s.gb == widget.gamesToWin - 1;

  void _rallyPoint(int p) {
    final s = _s;

    // Badminton doubles: if the serving side wins the rally, the server switches
    // courts with their partner and serves again. Receivers never switch.
    if (_sport.isBadminton && _doubles && s.rallyServer == p) {
      if (p == 0) {
        s.rightA = 1 - s.rightA;
      } else {
        s.rightB = 1 - s.rightB;
      }
    }

    if (p == 0) {
      s.a++;
    } else {
      s.b++;
    }
    if (_sport.winnerServes) s.rallyServer = p;

    if (_rallyGameWon(s.a, s.b) || _rallyGameWon(s.b, s.a)) {
      final winner = s.a > s.b ? 0 : 1;
      s.finished.add((s.a, s.b));
      if (winner == 0) {
        s.ga++;
      } else {
        s.gb++;
      }
      HapticFeedback.heavyImpact();
      if (s.ga >= widget.gamesToWin || s.gb >= widget.gamesToWin) {
        s.matchWinner = winner;
      } else {
        s.breakWinner = winner;
      }
      return;
    }

    // Badminton interval when the leading score reaches 11 (6 in games to 11).
    // In the deciding game the players also change ends.
    if (_sport.isBadminton && !s.intervalDone && max(s.a, s.b) == (widget.target + 1) ~/ 2) {
      s.intervalDone = true;
      s.showInterval = true;
      s.intervalEndChange = _isDecidingGame;
      if (s.intervalEndChange) s.p1OnLeft = !s.p1OnLeft;
    }
  }

  void _tennisPoint(int p) {
    final s = _s;
    if (p == 0) {
      s.a++;
    } else {
      s.b++;
    }
    final me = p == 0 ? s.a : s.b;
    final them = p == 0 ? s.b : s.a;

    if (s.tiebreak) {
      if (me >= 7 && me - them >= 2) {
        if (p == 0) {
          s.ga++;
        } else {
          s.gb++;
        }
        s.server = 1 - s.tbFirstServer;
        _tennisSetWon(p);
      }
      return;
    }

    if (me >= 4 && me - them >= 2) {
      if (p == 0) {
        s.ga++;
      } else {
        s.gb++;
      }
      s.a = 0;
      s.b = 0;
      s.server = 1 - s.server;
      HapticFeedback.mediumImpact();

      final setGames = widget.target;
      final gMe = p == 0 ? s.ga : s.gb;
      final gThem = p == 0 ? s.gb : s.ga;
      if (gMe >= setGames && gMe - gThem >= 2) {
        _tennisSetWon(p);
      } else if (s.ga == setGames && s.gb == setGames) {
        s.tiebreak = true;
        s.tbFirstServer = s.server;
      }
    }
  }

  void _tennisSetWon(int p) {
    final s = _s;
    s.finished.add((s.ga, s.gb));
    if (p == 0) {
      s.sa++;
    } else {
      s.sb++;
    }
    s.ga = 0;
    s.gb = 0;
    s.a = 0;
    s.b = 0;
    s.tiebreak = false;
    HapticFeedback.heavyImpact();
    if (s.sa >= widget.gamesToWin || s.sb >= widget.gamesToWin) {
      s.matchWinner = p;
    } else {
      s.breakWinner = p;
    }
  }

  void _startIntervalTimer() {
    _intervalTimer?.cancel();
    _intervalLeft = 60;
    _intervalTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _intervalLeft--);
      if (_intervalLeft <= 0) {
        t.cancel();
        HapticFeedback.heavyImpact();
      }
    });
  }

  void _resumeFromInterval() {
    _intervalTimer?.cancel();
    UIHelpers.hapticTap();
    setState(() {
      _s.showInterval = false;
      _s.intervalEndChange = false;
    });
  }

  void _undo() {
    if (_history.isEmpty) return;
    HapticFeedback.selectionClick();
    _intervalTimer?.cancel();
    setState(() => _s = _history.removeLast());
  }

  void _next() {
    UIHelpers.hapticTap();
    setState(() {
      _history.add(_s.copy());
      final s = _s;
      final winner = s.breakWinner;
      s.breakWinner = null;
      s.p1OnLeft = !s.p1OnLeft; // switch ends
      if (!_sport.isTennis) {
        s.a = 0;
        s.b = 0;
        s.intervalDone = false;
        if (_sport.winnerServes) {
          s.rallyServer = winner ?? s.rallyServer; // game winner serves first
        } else {
          s.server = 1 - s.server; // table tennis: first server alternates each game
        }
      }
    });
  }

  void _rematch() {
    UIHelpers.hapticDoublePulse();
    _intervalTimer?.cancel();
    setState(() {
      _s = _QState();
      _history.clear();
    });
  }

  // ---------------------------------------------------------------------------
  // Display helpers
  // ---------------------------------------------------------------------------

  List<String> _team(int p) => p == 0 ? widget.teamA : widget.teamB;
  String _name(int p) => _team(p).join(' & ');

  String _scoreText(int p) {
    final s = _s;
    final me = p == 0 ? s.a : s.b;
    if (!_sport.isTennis || s.tiebreak) return '$me';
    final them = p == 0 ? s.b : s.a;
    if (me >= 3 && them >= 3) {
      if (me == them) return '40';
      return me > them ? 'AD' : '40';
    }
    return const ['0', '15', '30', '40'][me.clamp(0, 3)];
  }

  String? get _statusBanner {
    final s = _s;
    if (_paused) return null;
    if (_sport.isTennis) {
      if (s.tiebreak) return 'TIEBREAK'.tr;
      if (s.a >= 3 && s.b >= 3 && s.a == s.b) return 'DEUCE'.tr;
      return null;
    }
    final deuceAt = widget.target - 1;
    if (s.a >= deuceAt && s.b >= deuceAt && s.a == s.b) return 'DEUCE'.tr;
    if (s.a == deuceAt && s.a > s.b || s.b == deuceAt && s.b > s.a) return 'GAME POINT'.tr;
    return null;
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final landscape = MediaQuery.of(context).orientation == Orientation.landscape;
    final left = _s.p1OnLeft ? 0 : 1;
    final halves = [_half(left), _half(1 - left)];

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(child: landscape ? Row(children: halves) : Column(children: halves)),
          SafeArea(
            child: Align(
              alignment: landscape ? Alignment.topCenter : Alignment.center,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  _controls(),
                  if (_statusBanner != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                      child: Text(_statusBanner!,
                          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: Colors.black)),
                    ),
                  ],
                ]),
              ),
            ),
          ),
          if (_s.showInterval) _intervalOverlay() else if (_paused) _resultOverlay(),
        ],
      ),
    );
  }

  Widget _half(int p) {
    final s = _s;
    final color = p == 0 ? _kBlue : _kOrange;
    final serving = _currentServer == p && !_paused;
    final receiving = !serving && !_paused;
    final dotsWon = _sport.isTennis ? (p == 0 ? s.sa : s.sb) : (p == 0 ? s.ga : s.gb);
    final tennisGames = p == 0 ? s.ga : s.gb;
    final badmintonHelper = _sport.isBadminton && !_paused;

    // Badminton: "Serve · RIGHT court · Ana" / "Receive · Bea"
    String? helperLine;
    if (badmintonHelper) {
      final court = _serveFromRight ? 'RIGHT' : 'LEFT';
      if (serving) {
        helperLine = _doubles
            ? '${"Serving".tr}: ${_team(p)[_serverIdx]} · ${"$court court".tr}'
            : '${"Serve from".tr} ${"$court court".tr}';
      } else if (receiving && _doubles) {
        helperLine = '${"Receiving".tr}: ${_team(p)[_receiverIdx]}';
      }
    }

    return Expanded(
      child: Material(
        color: color,
        child: InkWell(
          onTap: () => _point(p),
          splashColor: Colors.white24,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          _name(p),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800),
                        ),
                      ),
                      if (serving) ...[
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.circle, size: 10, color: color),
                            const SizedBox(width: 4),
                            Text('SERVE'.tr, style: TextStyle(color: color, fontWeight: FontWeight.w900, fontSize: 11)),
                          ]),
                        ),
                      ],
                    ],
                  ),
                  if (helperLine != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: serving ? 0.25 : 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(helperLine,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: serving ? 15 : 13,
                            fontWeight: serving ? FontWeight.w800 : FontWeight.w600,
                          )),
                    ),
                  ],
                  if (widget.gamesToWin > 1) ...[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(
                        widget.gamesToWin,
                        (i) => Container(
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i < dotsWon ? Colors.white : Colors.white24,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (_sport.isTennis) ...[
                    const SizedBox(height: 6),
                    Text('${"Games".tr}: $tennisGames',
                        style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
                  ],
                  Expanded(
                    child: FittedBox(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          _scoreText(p),
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 200, height: 1),
                        ),
                      ),
                    ),
                  ),
                  Text('Tap to score'.tr, style: const TextStyle(color: Colors.white60, fontSize: 12)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls() {
    Widget btn(IconData icon, String tip, VoidCallback onTap) => Tooltip(
          message: tip,
          child: InkResponse(
            onTap: onTap,
            radius: 26,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Icon(icon, color: Colors.white, size: 26),
            ),
          ),
        );

    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(30),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        btn(Icons.close_rounded, 'Exit'.tr, () => Navigator.pop(context)),
        btn(Icons.undo_rounded, 'Undo'.tr, _undo),
        btn(Icons.swap_horiz_rounded, 'Swap sides'.tr, () => setState(() => _s.p1OnLeft = !_s.p1OnLeft)),
      ]),
    );
  }

  Widget _card({required List<Widget> children}) {
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.7),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Material(
            color: const Color(0xFF151515),
            borderRadius: BorderRadius.circular(28),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: children),
            ),
          ),
        ),
      ),
    );
  }

  Widget _intervalOverlay() {
    final s = _s;
    final done = _intervalLeft <= 0;
    return _card(children: [
      const Text('⏱️', style: TextStyle(fontSize: 52)),
      const SizedBox(height: 6),
      Text('Interval'.tr, style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900)),
      const SizedBox(height: 4),
      Text('${s.a} – ${s.b}', style: const TextStyle(color: Colors.white70, fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 14),
      Text(
        done ? 'Time!'.tr : '$_intervalLeft s',
        style: TextStyle(color: done ? Colors.greenAccent : Colors.white, fontSize: 44, fontWeight: FontWeight.w900),
      ),
      if (s.intervalEndChange) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Colors.amber.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(14)),
          child: Row(children: [
            const Icon(Icons.swap_horiz_rounded, color: Colors.amber),
            const SizedBox(width: 10),
            Expanded(
              child: Text('Deciding game — change ends now. The screen has swapped sides for you.'.tr,
                  style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ],
      const SizedBox(height: 20),
      SizedBox(
        width: double.infinity,
        height: 54,
        child: FilledButton(
          onPressed: _resumeFromInterval,
          child: Text('Resume'.tr, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        ),
      ),
      TextButton(
        onPressed: _undo,
        child: Text('Undo last point'.tr, style: const TextStyle(color: Colors.white70)),
      ),
    ]);
  }

  Widget _resultOverlay() {
    final s = _s;
    final bool matchOver = s.matchWinner != null;
    final int winner = (s.matchWinner ?? s.breakWinner)!;
    final color = winner == 0 ? _kBlue : _kOrange;
    final (fa, fb) = s.finished.last;
    final tennis = _sport.isTennis;
    final unit = tennis ? 'set' : 'game';
    final wonA = tennis ? s.sa : s.ga;
    final wonB = tennis ? s.sb : s.gb;

    return _card(children: [
      Text(matchOver ? '🏆' : '🔥', style: const TextStyle(fontSize: 56)),
      const SizedBox(height: 8),
      Text(
        matchOver
            ? '${_name(winner)} ${(_doubles ? "win!" : "wins!").tr}'
            : '${_name(winner)} ${(_doubles ? "take the $unit" : "takes the $unit").tr}',
        textAlign: TextAlign.center,
        style: TextStyle(color: color, fontSize: 26, fontWeight: FontWeight.w900),
      ),
      const SizedBox(height: 6),
      Text(
        matchOver ? '${_name(0)} $wonA – $wonB ${_name(1)}' : '$fa – $fb  ·  ${(tennis ? "Sets" : "Games").tr} $wonA – $wonB',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.white70, fontSize: 16, fontWeight: FontWeight.w600),
      ),
      if (matchOver && s.finished.length > 1) ...[
        const SizedBox(height: 6),
        Text(s.finished.map((g) => '${g.$1}-${g.$2}').join('   '), style: const TextStyle(color: Colors.white38)),
      ],
      const SizedBox(height: 22),
      SizedBox(
        width: double.infinity,
        height: 54,
        child: matchOver
            ? FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: color),
                onPressed: _rematch,
                icon: const Icon(Icons.replay_rounded),
                label: Text('Rematch'.tr, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
              )
            : FilledButton(
                style: FilledButton.styleFrom(backgroundColor: color),
                onPressed: _next,
                child: Text('Next $unit · switch sides'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(
          child: TextButton(
            onPressed: _undo,
            child: Text('Undo last point'.tr, style: const TextStyle(color: Colors.white70)),
          ),
        ),
        if (matchOver)
          Expanded(
            child: TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text('Done'.tr, style: const TextStyle(color: Colors.white70)),
            ),
          ),
      ]),
    ]);
  }
}
