import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:aurum/auth_service.dart';
import 'package:aurum/language_service.dart';
import 'package:aurum/ui_helpers.dart';
import 'tt_models.dart';
import 'widgets/tt_banners.dart';
import 'widgets/tt_history.dart';
import 'widgets/tt_stats.dart';
import 'widgets/tt_team_column.dart';

class TableTennisMatch extends StatefulWidget {
  final String p1Name;
  final String p2Name;
  final String p3Name;
  final String p4Name;
  final bool isDoubles;
  final int setsToWin;
  final int initialP1Score;
  final int initialP2Score;
  final int initialP1Sets;
  final int initialP2Sets;
  final bool initialIsSetOver;
  final List<int> initialPointHistory;
  final List<SetSummary> initialSetSummaries;
  final bool initialP1TimeoutUsed;
  final bool initialP2TimeoutUsed;
  final bool initialP1OnLeft;
  final List<MatchLogEntry> initialLogs;
  final bool initialExpediteActive;
  final int initialGameTimeSeconds;
  final int activeTimerSeconds;
  final String activeTimerTitle;
  final int? initialTimerEndTime;
  final bool initialKeepRunningTimers;
  final int? initialLastSavedTimestamp;
  final int initialFirstServerOfMatch;
  final int initialFirstServerOfSet;
  final int initialFirstReceiverOfSet;
  final String matchId;
  final bool? isHost;

  const TableTennisMatch({
    super.key, 
    required this.p1Name, 
    required this.p2Name,
    this.p3Name = '',
    this.p4Name = '',
    this.isDoubles = false,
    required this.setsToWin,
    this.initialP1Score = 0,
    this.initialP2Score = 0,
    this.initialP1Sets = 0,
    this.initialP2Sets = 0,
    this.initialIsSetOver = false,
    this.initialPointHistory = const [],
    this.initialSetSummaries = const [],
    this.initialP1TimeoutUsed = false,
    this.initialP2TimeoutUsed = false,
    this.initialFirstServerOfMatch = 0,
    this.initialFirstServerOfSet = 0,
    this.initialFirstReceiverOfSet = 0,
    this.initialP1OnLeft = true,
    this.initialLogs = const [],
    this.initialExpediteActive = false,
    this.initialGameTimeSeconds = 0,
    this.activeTimerSeconds = 0,
    this.activeTimerTitle = '',
    this.initialTimerEndTime,
    this.initialKeepRunningTimers = false,
    this.initialLastSavedTimestamp,
    this.matchId = '',
    this.isHost,
  });

  @override
  State<TableTennisMatch> createState() => _TableTennisMatchState();
}

class _TableTennisMatchState extends State<TableTennisMatch> {
  late int player1Score;
  late int player2Score;
  late int player1Sets;
  late int player2Sets;
  late bool isSetOver;
  List<int> pointHistory = [];
  List<SetSummary> setSummaries = [];
  List<MatchLogEntry> logs = [];
  bool isFinished = false;
  bool p1TimeoutUsed = false;
  bool p2TimeoutUsed = false;
  late int firstServerOfMatch;
  late bool p1OnLeftOfMatch;
  late int firstServerOfSet;
  late int firstReceiverOfSet;
  int _activeTimerSeconds = 0;
  String _activeTimerTitle = '';
  int? _timerEndTime;
  Timer? _activeTimer;
  
  bool expediteActive = false;
  int gameTimeSeconds = 0;
  bool keepRunningTimers = false;
  int _lastSavedTimestamp = 0;
  Timer? _expediteInternalTimer;
  StreamSubscription? _matchSubscription;
  final AuthService _authService = AuthService();
  bool _isHost = true;
  
  final List<MatchState> _history = [];
  final List<MatchState> _redoHistory = [];

  @override
  void initState() {
    super.initState();
    _isHost = widget.isHost ?? (widget.matchId.isEmpty || widget.matchId.startsWith('tour_'));
    player1Score = widget.initialP1Score;
    player2Score = widget.initialP2Score;
    player1Sets = widget.initialP1Sets;
    player2Sets = widget.initialP2Sets;
    isSetOver = widget.initialIsSetOver;
    pointHistory = List<int>.from(widget.initialPointHistory);
    setSummaries = List<SetSummary>.from(widget.initialSetSummaries);
    p1TimeoutUsed = widget.initialP1TimeoutUsed;
    p2TimeoutUsed = widget.initialP2TimeoutUsed;
    firstServerOfMatch = widget.initialFirstServerOfMatch;
    p1OnLeftOfMatch = widget.initialP1OnLeft;
    firstServerOfSet = widget.initialFirstServerOfSet;
    firstReceiverOfSet = widget.initialFirstReceiverOfSet;
    logs = List<MatchLogEntry>.from(widget.initialLogs);
    expediteActive = widget.initialExpediteActive;
    gameTimeSeconds = widget.initialGameTimeSeconds;
    keepRunningTimers = widget.initialKeepRunningTimers;
    _lastSavedTimestamp = widget.initialLastSavedTimestamp ?? DateTime.now().millisecondsSinceEpoch;

    if (keepRunningTimers && _lastSavedTimestamp > 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final elapsedSeconds = (now - _lastSavedTimestamp) ~/ 1000;
      if (elapsedSeconds > 0 && !isFinished && !isSetOver) {
        gameTimeSeconds += elapsedSeconds;
      }
    }
    _lastSavedTimestamp = DateTime.now().millisecondsSinceEpoch;
    
    _activeTimerSeconds = widget.activeTimerSeconds;
    _activeTimerTitle = widget.activeTimerTitle;
    _timerEndTime = widget.initialTimerEndTime;

    _checkMatchWinner();
    _startInternalExpediteTimer();
    _listenToMatchStatus();
    
    if (_timerEndTime != null) {
      _startLocalTimerFromEndTime(_activeTimerTitle, _timerEndTime!);
    } else if (_activeTimerSeconds > 0) {
      _startMatchTimer(_activeTimerTitle, _activeTimerSeconds);
    }
    
    _persistMatch();

    if (firstServerOfMatch == 0 && _activeTimerSeconds == 0) {
      p1OnLeftOfMatch = Random().nextBool();
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || isFinished || _isAnySuspended) return;
        if (_isHost) {
          await _promptTossWinner();
          if (!mounted || isFinished || _isAnySuspended) return;
          _promptWarmup();
        }
      });
    }
  }

  @override
  void dispose() {
    _matchSubscription?.cancel();
    _activeTimer?.cancel();
    _expediteInternalTimer?.cancel();
    ScaffoldMessenger.of(context).clearSnackBars();
    super.dispose();
  }

  void _listenToMatchStatus() {
    if (widget.matchId.isEmpty) return;

    if (widget.matchId.startsWith('tour_')) {
      final parts = widget.matchId.split('_');
      if (parts.length >= 4) {
        final cId = parts[1];
        final tId = parts[2];
        final mId = parts.sublist(3).join('_');

        _matchSubscription = FirebaseFirestore.instance
            .collection('clubs')
            .doc(cId)
            .collection('tournaments')
            .doc(tId)
            .collection('matches')
            .doc(mId)
            .snapshots()
            .listen((doc) {
          if (doc.exists) {
            final data = doc.data() ?? {};
            if (data['status'] == 'completed' && !isFinished) {
              setState(() => isFinished = true);
            }
          }
        });
      }
      return;
    }

    _matchSubscription = FirebaseFirestore.instance
        .collection('active_matches')
        .doc(widget.matchId)
        .snapshots()
        .listen((doc) {
      if (doc.exists) {
        String status = doc.get('status') ?? 'playing';
        
        // Determine host status
        final cloudHostUid = doc.get('hostUid');
        final currentUid = _authService.currentUser?.uid;
        _isHost = cloudHostUid == currentUid;

        if (status == 'forfeited' && !isFinished) {
          setState(() {
            isFinished = true;
          });
          if (!mounted) return;
          showDialog(
            context: context,
            builder: (context) => AlertDialog(
              title: Text('Match Ended'.tr),
              content: Text('A participant has forfeited the match.'.tr),
              actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text('OK'.tr))],
            ),
          );
        }

        // If we are NOT the host, sync score and state from cloud
        if (!_isHost) {
          final matchData = doc.data()?['matchData'] ?? {};
          if (matchData.isNotEmpty) {
            _syncFromCloud(matchData);
          }
        }
      } else {
        // Document was deleted (match ended or discarded by host)
        if (!_isHost && mounted) {
          Navigator.of(context).pop();
          ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(
            const SnackBar(content: Text('Match ended by host.')),
          );
        }
      }
    });
  }

  void _syncFromCloud(Map<String, dynamic> data) {
    int cloudP1Score = data['p1Score'] ?? player1Score;
    int cloudP2Score = data['p2Score'] ?? player2Score;
    int cloudP1Sets = data['p1Sets'] ?? player1Sets;
    int cloudP2Sets = data['p2Sets'] ?? player2Sets;
    bool cloudIsSetOver = data['isSetOver'] ?? isSetOver;

    int localTotal = player1Score + player2Score;
    int cloudTotal = cloudP1Score + cloudP2Score;
    int localSetsTotal = player1Sets + player2Sets;
    int cloudSetsTotal = cloudP1Sets + cloudP2Sets;

    // A match "progressed" if a point was scored or a set ended
    bool matchProgressed = cloudTotal > localTotal || cloudSetsTotal > localSetsTotal || (cloudIsSetOver && !isSetOver);

    // Only hide current reminders if the match actually moved to a new state
    if (matchProgressed && mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }

    setState(() {
      player1Score = cloudP1Score;
      player2Score = cloudP2Score;
      player1Sets = cloudP1Sets;
      player2Sets = cloudP2Sets;
      isSetOver = cloudIsSetOver;
      
      p1TimeoutUsed = data['p1TimeoutUsed'] ?? p1TimeoutUsed;
      p2TimeoutUsed = data['p2TimeoutUsed'] ?? p2TimeoutUsed;
      expediteActive = data['expediteActive'] ?? expediteActive;
      gameTimeSeconds = data['gameTimeSeconds'] ?? gameTimeSeconds;
      keepRunningTimers = data['keepRunningTimers'] ?? keepRunningTimers;
      
      firstServerOfMatch = data['firstServerOfMatch'] ?? firstServerOfMatch;
      firstServerOfSet = data['firstServerOfSet'] ?? firstServerOfSet;
      firstReceiverOfSet = data['firstReceiverOfSet'] ?? firstReceiverOfSet;
      p1OnLeftOfMatch = data['p1OnLeft'] ?? p1OnLeftOfMatch;

      String newTitle = data['activeTimerTitle'] ?? '';
      int? newEndTime = data['timerEndTime'];
      
      if (newEndTime != null && newEndTime != _timerEndTime) {
         _timerEndTime = newEndTime;
         _activeTimerTitle = newTitle;
         _startLocalTimerFromEndTime(newTitle, newEndTime);
      } else if (newEndTime == null && _timerEndTime != null) {
         _stopMatchTimer();
      }
      
      // Reminders for non-hosts (stay until next point is synced)
      if (!_isHost && matchProgressed) {
        // 1. Towel break (every 6 points)
        if (cloudTotal % 6 == 0 && !isSetOver && cloudTotal > 0) {
          ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(const SnackBar(
            content: Text('Towel Break Reminder! 🧻'), 
            duration: Duration(minutes: 30), 
            backgroundColor: Colors.blueGrey
          ));
        }
        
        // 2. Side switch in Decider (at 5 points)
        if (_isDecider && (player1Score == 5 || player2Score == 5)) {
          ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(const SnackBar(
            content: Text('Decider: Switch Sides! ↔️'), 
            backgroundColor: Colors.orange, 
            duration: Duration(minutes: 30)
          ));
        }

        // 3. Side switch at end of set
        if (isSetOver && !isFinished) {
          ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(const SnackBar(
            content: Text('Switch Sides! ↔️'), 
            backgroundColor: Colors.orange, 
            duration: Duration(minutes: 30)
          ));
        }
      }

      // Update history and summaries for participants
      if (data['pointHistory'] != null) {
        pointHistory = List<int>.from(data['pointHistory']);
      }
      if (data['setSummaries'] != null) {
        setSummaries = (data['setSummaries'] as List)
            .map((s) => SetSummary.fromMap(s))
            .toList();
      }
      
      // Update logs if provided
      if (data['logs'] != null) {
        logs = (data['logs'] as List).map((p) => MatchLogEntry.fromMap(p)).toList();
      }
      
      _checkMatchWinner();
    });
  }

  void _startLocalTimerFromEndTime(String title, int endTime) {
    _activeTimer?.cancel();
    _activeTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      int now = DateTime.now().millisecondsSinceEpoch;
      int remaining = ((endTime - now) / 1000).round();
      if (remaining > 0) {
        setState(() => _activeTimerSeconds = remaining);
      } else {
        _stopMatchTimer();
      }
    });
  }

  void _startInternalExpediteTimer() {
    _expediteInternalTimer?.cancel();
    _expediteInternalTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!isFinished && !isSetOver && _activeTimerSeconds == 0) {
        setState(() {
          gameTimeSeconds++;
          if (!expediteActive && gameTimeSeconds >= 600 && (player1Score + player2Score < 18)) {
            _activateExpedite();
          }
        });
      }
    });
  }

  void _activateExpedite() {
    setState(() {
      expediteActive = true;
      logs.add(MatchLogEntry(
        type: 'expedite',
        setNum: setSummaries.length + 1,
        p1Score: player1Score,
        p2Score: player2Score,
      ));
    });
    _persistMatch();
  }

  void _promptWarmup() async {
    if (isFinished || _isAnySuspended) return;

    bool? startWarmup = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('Match Ready'.tr),
        content: Text('Would you like to start the official 2-minute warmup?'.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Skip Warmup'.tr)),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), child: Text('Start Warmup'.tr)),
        ],
      ),
    );
    if (startWarmup == true) _startMatchTimer('Warmup', 120);
  }

  void _startMatchTimer(String title, int seconds) {
    _activeTimer?.cancel();
    int endTime = DateTime.now().millisecondsSinceEpoch + (seconds * 1000);
    setState(() {
      _activeTimerTitle = title;
      _activeTimerSeconds = seconds;
      _timerEndTime = endTime;
    });
    _activeTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      int now = DateTime.now().millisecondsSinceEpoch;
      int remaining = ((endTime - now) / 1000).round();
      if (remaining > 0) {
        setState(() => _activeTimerSeconds = remaining);
      } else {
        _stopMatchTimer();
      }
    });
    if (_isHost) _persistMatch();
  }

  void _stopMatchTimer() {
    _activeTimer?.cancel();
    bool wasSetOver = isSetOver;
    setState(() {
      _activeTimerSeconds = 0;
      _activeTimerTitle = '';
      _timerEndTime = null;
      if (_isHost && wasSetOver) {
        player1Score = 0;
        player2Score = 0;
        pointHistory = [];
        isSetOver = false;
        gameTimeSeconds = 0; 
        
        int servingTeam = ((player1Sets + player2Sets) % 2 == 0) ? (firstServerOfMatch <= 2 ? 1 : 2) : (firstServerOfMatch <= 2 ? 2 : 1);
        _selectServerAndReceiver(servingTeam, isFirstGame: false);
      }
    });
    if (_isHost) _persistMatch();
  }

  Future<void> _pushMatchDataToCloud() async {
    // Tournament matches have no active_matches doc; their result is recorded on finish.
    if (widget.matchId.isEmpty || !_isHost || widget.matchId.startsWith('tour_')) return;

    try {
      await FirebaseFirestore.instance
          .collection('active_matches')
          .doc(widget.matchId)
          .update({
        'matchData': {
          'p1Name': widget.p1Name,
          'p2Name': widget.p2Name,
          'p3Name': widget.p3Name,
          'p4Name': widget.p4Name,
          'isDoubles': widget.isDoubles,
          'p1Score': player1Score,
          'p2Score': player2Score,
          'p1Sets': player1Sets,
          'p2Sets': player2Sets,
          'isSetOver': isSetOver,
          'setsToWin': widget.setsToWin,
          'p1TimeoutUsed': p1TimeoutUsed,
          'p2TimeoutUsed': p2TimeoutUsed,
          'expediteActive': expediteActive,
          'gameTimeSeconds': gameTimeSeconds,
          'keepRunningTimers': keepRunningTimers,
          'lastSavedTimestamp': _lastSavedTimestamp,
          'activeTimerSeconds': _activeTimerSeconds,
          'activeTimerTitle': _activeTimerTitle,
          'timerEndTime': _timerEndTime,
          'firstServerOfMatch': firstServerOfMatch,
          'firstServerOfSet': firstServerOfSet,
          'firstReceiverOfSet': firstReceiverOfSet,
          'p1OnLeft': p1OnLeftOfMatch,
          'pointHistory': pointHistory,
          'setSummaries': setSummaries.map((s) => s.toMap()).toList(),
          'logs': logs.map((p) => p.toMap()).toList(),
        },
        'lastUpdate': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint("Error pushing match data to cloud: $e");
    }
  }

  Future<void> _persistMatch() async {
    _lastSavedTimestamp = DateTime.now().millisecondsSinceEpoch;
    if (_isHost) {
      _pushMatchDataToCloud();
    }
    // Local persistence
    final prefs = await SharedPreferences.getInstance();
    final data = jsonEncode({
      'p1Name': widget.p1Name,
      'p2Name': widget.p2Name,
      'p3Name': widget.p3Name,
      'p4Name': widget.p4Name,
      'isDoubles': widget.isDoubles,
      'p1Score': player1Score,
      'p2Score': player2Score,
      'p1Sets': player1Sets,
      'p2Sets': player2Sets,
      'isSetOver': isSetOver,
      'pointHistory': pointHistory,
      'setSummaries': setSummaries.map((s) => s.toMap()).toList(),
      'setsToWin': widget.setsToWin,
      'p1TimeoutUsed': p1TimeoutUsed,
      'p2TimeoutUsed': p2TimeoutUsed,
      'firstServerOfMatch': firstServerOfMatch,
      'firstServerOfSet': firstServerOfSet,
      'firstReceiverOfSet': firstReceiverOfSet,
      'p1OnLeft': p1OnLeftOfMatch,
      'logs': logs.map((p) => p.toMap()).toList(),
      'expediteActive': expediteActive,
      'gameTimeSeconds': gameTimeSeconds,
      'keepRunningTimers': keepRunningTimers,
      'lastSavedTimestamp': _lastSavedTimestamp,
      'activeTimerSeconds': _activeTimerSeconds,
      'activeTimerTitle': _activeTimerTitle,
      'timerEndTime': _timerEndTime,
      'matchId': widget.matchId,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    await prefs.setString('active_tt_match', data);

    // Cloud persistence (if host)
    if (_isHost) {
      _pushMatchDataToCloud();
    }
  }

  Future<void> _clearPersistedMatch() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('active_tt_match');
  }

  void _saveState() {
    _history.add(MatchState(
      p1Score: player1Score,
      p2Score: player2Score,
      p1Sets: player1Sets,
      p2Sets: player2Sets,
      isSetOver: isSetOver,
      pointHistory: List<int>.from(pointHistory),
      setSummaries: List<SetSummary>.from(setSummaries),
      p1TimeoutUsed: p1TimeoutUsed,
      p2TimeoutUsed: p2TimeoutUsed,
      firstServerOfMatch: firstServerOfMatch,
      firstServerOfSet: firstServerOfSet,
      firstReceiverOfSet: firstReceiverOfSet,
      p1OnLeft: p1OnLeftOfMatch,
      logs: List<MatchLogEntry>.from(logs),
      expediteActive: expediteActive,
      gameTimeSeconds: gameTimeSeconds,
      activeTimerSeconds: _activeTimerSeconds,
      activeTimerTitle: _activeTimerTitle,
    ));
    if (_history.length > 50) _history.removeAt(0);
    _redoHistory.clear(); // Clear redo history on new action
    _persistMatch();
  }

  Future<void> _promptTossWinner() async {
    if (isFinished || _isAnySuspended) return;

    int tossWinnerTeam = Random().nextBool() ? 1 : 2;
    String winnerDisplay = widget.isDoubles 
        ? "Team $tossWinnerTeam" 
        : (tossWinnerTeam == 1 ? widget.p1Name : widget.p2Name);
    
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('Coin Toss Result'.tr),
        content: Text('$winnerDisplay ${"won the toss!".tr}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text('Continue'.tr)),
        ],
      ),
    );
    await _promptInitialServiceChoice(tossWinnerTeam);
  }

  Future<void> _promptInitialServiceChoice(int tossWinnerTeam) async {
    if (isFinished || _isAnySuspended) return;
    String winnerDisplay = widget.isDoubles 
        ? "Team $tossWinnerTeam" 
        : (tossWinnerTeam == 1 ? widget.p1Name : widget.p2Name);
    
    String loserDisplay = widget.isDoubles
        ? "Team ${3 - tossWinnerTeam}"
        : (tossWinnerTeam == 1 ? widget.p2Name : widget.p1Name);

    int? winnerAction = await showDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('$winnerDisplay ${"won the toss!".tr}'),
        content: Text('What would you like to do?'.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 1), child: Text('Choose Service'.tr)),
          TextButton(onPressed: () => Navigator.pop(context, 2), child: Text('Choose Side (Home/Away)'.tr)),
          TextButton(onPressed: () => Navigator.pop(context, 3), child: Text('Let Opponent Choose'.tr)),
        ],
      ),
    );

    if (!mounted) return;

    int servingTeam = 1;
    bool p1StartsLeft = true;

    if (winnerAction == 3) {
      if (!context.mounted) return;
      int? loserAction = await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text('$loserDisplay: ${"Opponent deferred to you!".tr}'),
          content: Text('What would you like to choose?'.tr),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, 1), child: Text('Choose Service'.tr)),
            TextButton(onPressed: () => Navigator.pop(context, 2), child: Text('Choose Side (Home/Away)'.tr)),
          ],
        ),
      );
      if (!mounted) return;
      
      if (loserAction == 1) {
        servingTeam = await _pickService(3 - tossWinnerTeam, loserDisplay);
        p1StartsLeft = await _pickSide(tossWinnerTeam, winnerDisplay);
      } else {
        p1StartsLeft = await _pickSide(3 - tossWinnerTeam, loserDisplay);
        servingTeam = await _pickService(tossWinnerTeam, winnerDisplay);
      }
    } else if (winnerAction == 1) {
      servingTeam = await _pickService(tossWinnerTeam, winnerDisplay);
      p1StartsLeft = await _pickSide(3 - tossWinnerTeam, loserDisplay);
    } else {
      p1StartsLeft = await _pickSide(tossWinnerTeam, winnerDisplay);
      servingTeam = await _pickService(3 - tossWinnerTeam, loserDisplay);
    }

    setState(() {
      p1OnLeftOfMatch = p1StartsLeft;
    });
    
    await _selectServerAndReceiver(servingTeam, isFirstGame: true);
  }

  Future<int> _pickService(int choosingTeam, String display) async {
    int? choice = await showDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('$display: ${"Serve or Receive?".tr}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 1), child: Text('Serve First'.tr)),
          TextButton(onPressed: () => Navigator.pop(context, 2), child: Text('Receive First'.tr)),
        ],
      ),
    );
    return (choice == 1) ? choosingTeam : (3 - choosingTeam);
  }

  Future<bool> _pickSide(int choosingTeam, String display) async {
    int? choice = await showDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('$display: ${"Which side to start at? (Home/Away)".tr}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 1), child: Text('Home Side'.tr)),
          TextButton(onPressed: () => Navigator.pop(context, 2), child: Text('Away Side'.tr)),
        ],
      ),
    );
    bool choosingIsTeam1 = choosingTeam == 1;
    return (choice == 1) ? choosingIsTeam1 : !choosingIsTeam1;
  }

  Future<void> _selectServerAndReceiver(int servingTeam, {required bool isFirstGame}) async {
    if (isFinished || _isAnySuspended) return;
    _saveState();
    int? server;
    String teamDisplay = widget.isDoubles ? "Team $servingTeam" : (servingTeam == 1 ? widget.p1Name : widget.p3Name);

    if (widget.isDoubles) {
      if (!mounted) return;
      server = await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text('$teamDisplay: Select Server'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, servingTeam == 1 ? 1 : 3), child: Text(servingTeam == 1 ? widget.p1Name : widget.p3Name)),
            TextButton(onPressed: () => Navigator.pop(context, servingTeam == 1 ? 2 : 4), child: Text(servingTeam == 1 ? widget.p2Name : widget.p4Name)),
          ],
        ),
      );
      
      if (server != null) {
        int receiver;
        if (isFirstGame) {
          int receivingTeam = 3 - servingTeam;
          String rTeamDisplay = "Team $receivingTeam";
          if (!mounted) return;
          final dialogCtx = context;
          if (!dialogCtx.mounted) return;
          receiver = await showDialog<int>(
            context: dialogCtx,
            barrierDismissible: false,
            builder: (context) => AlertDialog(
              title: Text('$rTeamDisplay: Select Receiver'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context, receivingTeam == 1 ? 1 : 3), child: Text(receivingTeam == 1 ? widget.p1Name : widget.p3Name)),
                TextButton(onPressed: () => Navigator.pop(context, receivingTeam == 1 ? 2 : 4), child: Text(receivingTeam == 1 ? widget.p2Name : widget.p4Name)),
              ],
            ),
          ) ?? (receivingTeam == 1 ? 1 : 3);
          if (!mounted) return;
        } else {
          receiver = _getAutomaticReceiver(server);
        }
        
        setState(() {
          if (isFirstGame) firstServerOfMatch = server!;
          firstServerOfSet = server!;
          firstReceiverOfSet = receiver;
        });
      }
    } else {
      setState(() {
        int s = servingTeam == 1 ? 1 : 2;
        if (isFirstGame) firstServerOfMatch = s;
        firstServerOfSet = s;
        firstReceiverOfSet = 0;
      });
    }
    _persistMatch();
  }

  int _getAutomaticReceiver(int server) {
    if (setSummaries.isEmpty) return (server <= 2 ? 3 : 1);
    final lastSet = setSummaries.last;
    List<int> rotation = TTRotationLogic.calculateRotation(lastSet.firstServer, lastSet.firstReceiver, widget.isDoubles, (setSummaries.length == (widget.setsToWin * 2) - 2), lastSet.p1Score, lastSet.p2Score);
    int idx = rotation.indexOf(server);
    int serverToChosenServerIdx = (idx - 1 + 4) % 4;
    return rotation[serverToChosenServerIdx];
  }

  bool get _isDecider => (player1Sets + player2Sets) == (widget.setsToWin * 2) - 2;

  TTServerResults get _currentRotation {
    return TTRotationLogic.getRotationAtPoint(
      fs: firstServerOfSet,
      fr: firstReceiverOfSet,
      isDoubles: widget.isDoubles,
      isDecider: _isDecider,
      pointSequence: pointHistory,
      expediteActive: expediteActive,
    );
  }

  int get _currentServer => _currentRotation.server;
  int get _currentReceiver => _currentRotation.receiver;

  String _getPlayerSide(int playerNum) {
    int currentSetNum = player1Sets + player2Sets;
    bool isSetEven = currentSetNum % 2 == 0;
    bool p1OnLeftInSet = isSetEven ? p1OnLeftOfMatch : !p1OnLeftOfMatch;
    bool finalP1OnLeft = p1OnLeftInSet;
    if (_isDecider && (player1Score >= 5 || player2Score >= 5)) finalP1OnLeft = !p1OnLeftInSet;
    bool isTeam1 = widget.isDoubles ? (playerNum == 1 || playerNum == 2) : (playerNum == 1);
    return isTeam1 ? (finalP1OnLeft ? 'HOME' : 'AWAY') : (finalP1OnLeft ? 'AWAY' : 'HOME');
  }

  void _updateScore(int teamNum, int delta, {bool isPenalty = false}) {
    if (isFinished && delta > 0) return;
    if (_activeTimerSeconds > 0 && delta > 0) return; // Block changes during break
    if (!isPenalty) _saveState();
    UIHelpers.hapticScore();
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() {
      if (isSetOver && delta > 0) _stopMatchTimer();
      if (teamNum == 1) {
        player1Score = (player1Score + delta).clamp(0, 99);
        if (delta > 0) { for (int i = 0; i < delta; i++) {
          pointHistory.add(1);
        } }
        else if (pointHistory.isNotEmpty && pointHistory.last == 1) { pointHistory.removeLast(); }
      } else {
        player2Score = (player2Score + delta).clamp(0, 99);
        if (delta > 0) { for (int i = 0; i < delta; i++) {
          pointHistory.add(2);
        } }
        else if (pointHistory.isNotEmpty && pointHistory.last == 2) { pointHistory.removeLast(); }
      }
      if (delta > 0) {
        if (_isDecider && (player1Score == 5 || player2Score == 5)) {
          ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(const SnackBar(
            content: Text('Decider: Switch Ends! ↔️'), 
            backgroundColor: Colors.orange, 
            duration: Duration(minutes: 30)
          ));
        }
        _checkSetWinner();
        int totalPoints = player1Score + player2Score;
        if (totalPoints > 0 && totalPoints % 6 == 0 && !isSetOver) {
          ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(const SnackBar(
            content: Text('Towel Break Reminder! 🧻'), 
            duration: Duration(minutes: 30), 
            backgroundColor: Colors.blueGrey
          ));
        }
      } else {
        isSetOver = false;
        _checkMatchWinner();
      }
    });
    _persistMatch();
  }

  void _useTimeout(int playerNum) {
    if (_activeTimerSeconds > 0) return; // Block during break
    _saveState();
    setState(() {
      if (playerNum == 1 || playerNum == 2) {
        p1TimeoutUsed = true;
      } else {
        p2TimeoutUsed = true;
      }
      logs.add(MatchLogEntry(type: 'timeout', playerNum: playerNum, setNum: setSummaries.length + 1, p1Score: player1Score, p2Score: player2Score));
    });
    _startMatchTimer('Timeout'.tr, 60);
  }

  void _issuePenalty(int playerNum, String type) async {
    if (_activeTimerSeconds > 0) return; // Block during break

    final TextEditingController reasonController = TextEditingController();
    int actualPlayerNum = playerNum;
    int teamNum = widget.isDoubles ? (playerNum <= 2 ? 1 : 2) : (playerNum == 1 ? 1 : 2);

    if (widget.isDoubles) {
      int? selected = await showDialog<int>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Which player?'.tr),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(title: Text(teamNum == 1 ? widget.p1Name : widget.p3Name), onTap: () => Navigator.pop(context, teamNum == 1 ? 1 : 3)),
              ListTile(title: Text(teamNum == 1 ? widget.p2Name : widget.p4Name), onTap: () => Navigator.pop(context, teamNum == 1 ? 2 : 4)),
            ]),
          ),
        ),
      );
      if (selected == null) return;
      actualPlayerNum = selected;
    }

    int teamPenalties = logs.where((p) => p.type == 'penalty' && ((teamNum == 1 && (widget.isDoubles ? (p.playerNum == 1 || p.playerNum == 2) : p.playerNum == 1)) || (teamNum == 2 && (widget.isDoubles ? (p.playerNum == 3 || p.playerNum == 4) : p.playerNum == 2)))).length;
    if (teamPenalties >= 4) return;

    String cardName = teamPenalties == 0 ? 'Yellow Card (Warning)'.tr : teamPenalties == 1 ? 'Yellow + Red Card (+1 point)'.tr : teamPenalties == 2 ? 'Yellow + Red Card (+2 points)'.tr : 'Red Card (Suspension Warning)'.tr;
    if (!mounted) return;
    final dialogCtx = context;
    if (!dialogCtx.mounted) return;
    String? reason = await showDialog<String>(
      context: dialogCtx, 
      builder: (context) => AlertDialog(
        title: Text('${"Issue".tr} $cardName'), 
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: reasonController, 
                decoration: InputDecoration(hintText: 'Reason (Optional)'.tr, border: const OutlineInputBorder()), 
                autofocus: true,
              ),
            ],
          ),
        ), 
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel'.tr)), 
          ElevatedButton(onPressed: () => Navigator.pop(context, reasonController.text.trim()), child: Text('Confirm'.tr))
        ],
      ),
    );

    if (!mounted) return;
    if (reason != null) {
      _saveState();
      setState(() {
        int logP1 = player1Score; int logP2 = player2Score;
        String finalCardType = '';
        if (teamPenalties == 0) { finalCardType = 'yellow'; } 
        else if (teamPenalties == 1) { finalCardType = 'yellow-red-1'; _updateScore(teamNum == 1 ? 2 : 1, 1, isPenalty: true); } 
        else if (teamPenalties == 2) { finalCardType = 'yellow-red-2'; _updateScore(teamNum == 1 ? 2 : 1, 2, isPenalty: true); } 
        else { finalCardType = 'red-suspension'; }
        logs.add(MatchLogEntry(type: 'penalty', playerNum: actualPlayerNum, cardType: finalCardType, reason: reason.isEmpty ? 'Offense' : reason, setNum: setSummaries.length + 1, p1Score: logP1, p2Score: logP2));
      });
      _persistMatch();
    }
  }

  void _checkSetWinner() {
    if (!isSetOver && (player1Score >= 11 || player2Score >= 11) && (player1Score - player2Score).abs() >= 2) {
      if (player1Score > player2Score) {
        player1Sets++;
      } else {
        player2Sets++;
      }
      isSetOver = true;
      setSummaries.add(SetSummary(p1Score: player1Score, p2Score: player2Score, pointSequence: List<int>.from(pointHistory), isExpediteSet: expediteActive, firstServer: firstServerOfSet, firstReceiver: firstReceiverOfSet));
      _checkMatchWinner();
      if (!isFinished) {
         _startMatchTimer('Set Break', 60);
         WidgetsBinding.instance.addPostFrameCallback((_) { 
           ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(const SnackBar(
             content: Text('Switch Sides! ↔️'), 
             backgroundColor: Colors.orange, 
             duration: Duration(minutes: 30)
           )); 
         });
      }
    }
  }

  Future<void> _recordMatchResult() async {
    if (widget.matchId.startsWith('tour_')) {
      {
        List<SetSummary> finalSets = List.from(setSummaries);
        if (pointHistory.isNotEmpty || player1Score > 0 || player2Score > 0) {
          finalSets.add(SetSummary(
            p1Score: player1Score,
            p2Score: player2Score,
            pointSequence: List<int>.from(pointHistory),
            isExpediteSet: expediteActive,
            firstServer: firstServerOfSet,
            firstReceiver: firstReceiverOfSet,
          ));
        }

        final scoreText = '$player1Sets-$player2Sets';

        try {
          // Resolves real player uids from the bracket match (we only know display names here).
          await _authService.recordLiveTournamentResult(
            liveMatchId: widget.matchId,
            side1Won: player1Sets > player2Sets,
            scoreText: scoreText,
            logs: logs.map((l) => l.toMap()).toList(),
            setSummaries: finalSets.map((s) => s.toMap()).toList(),
          );
        } catch (e) {
          debugPrint('Could not record tournament result: $e');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Could not save the tournament result: $e'), backgroundColor: Colors.redAccent),
            );
          }
        }
      }
    }
  }

  void _checkMatchWinner() {
    setState(() {
      isFinished = (player1Sets >= widget.setsToWin || player2Sets >= widget.setsToWin);
    });
    if (isFinished) {
      _recordMatchResult();
    }
  }

  bool get _isAnySuspended => logs.any((p) => p.type == 'penalty' && p.cardType == 'red-suspension');

  Map<String, dynamic> _calculateStats(int teamNum) {
    int totalPoints = 0, pointsOnServe = 0, servesTotal = 0, longestStreak = 0, currentStreak = 0;
    bool isCalcTeam1 = teamNum == 1;
    List<SetSummary> allSets = List.from(setSummaries);
    if (pointHistory.isNotEmpty || player1Score > 0 || player2Score > 0) { 
      allSets.add(SetSummary(p1Score: player1Score, p2Score: player2Score, pointSequence: List<int>.from(pointHistory), isExpediteSet: expediteActive, firstServer: firstServerOfSet, firstReceiver: firstReceiverOfSet)); 
    }
    
    for (int i = 0; i < allSets.length; i++) {
      final set = allSets[i];
      if (set.firstServer == 0) continue;
      
      int p1PointsInSet = 0, p2PointsInSet = 0;
      int currentRotationIdx = 0;
      int pointsInCurrentStint = 0;
      bool hasSwitchedInDecider = false;
      bool isDeciderSet = (i == (widget.setsToWin * 2) - 2);

      for (int winner in set.pointSequence) {
        int stintSize = (set.isExpediteSet || (p1PointsInSet >= 10 && p2PointsInSet >= 10)) ? 1 : 2;
        
        if (isDeciderSet && !hasSwitchedInDecider && (p1PointsInSet >= 5 || p2PointsInSet >= 5)) {
           hasSwitchedInDecider = true;
        }

        List<int> rotation = hasSwitchedInDecider 
            ? TTRotationLogic.getSwitchedRotation(set.firstServer, set.firstReceiver)
            : TTRotationLogic.getNormalRotation(set.firstServer, set.firstReceiver, widget.isDoubles);
        
        int currentServer = rotation[currentRotationIdx];
        
        bool isServerTeam1 = widget.isDoubles ? (currentServer <= 2) : (currentServer == 1);
        bool pointWonByTeam1 = (winner == 1);
        bool calcTeamWonPoint = (isCalcTeam1 == pointWonByTeam1);
        bool calcTeamIsServing = (isCalcTeam1 == isServerTeam1);

        if (calcTeamWonPoint) {
           totalPoints++; currentStreak++; if (currentStreak > longestStreak) longestStreak = currentStreak; 
           if (calcTeamIsServing) pointsOnServe++; 
        } else { currentStreak = 0; }
        if (calcTeamIsServing) servesTotal++;

        if (winner == 1) {
          p1PointsInSet++;
        } else {
          p2PointsInSet++;
        }
        
        pointsInCurrentStint++;
        if (pointsInCurrentStint >= stintSize) {
           pointsInCurrentStint = 0;
           currentRotationIdx = (currentRotationIdx + 1) % (widget.isDoubles ? 4 : 2);
        }
      }
      currentStreak = 0;
    }
    return {'totalPoints': totalPoints, 'serveWinRate': servesTotal > 0 ? (pointsOnServe / servesTotal * 100) : 0.0, 'longestStreak': longestStreak};
  }

  bool get _allPointsReset =>
      player1Score == 0 &&
      player2Score == 0 &&
      player1Sets == 0 &&
      player2Sets == 0 &&
      pointHistory.isEmpty &&
      setSummaries.isEmpty;

  void _undo() {
    if (!_isHost) return;
    final bool wasAllPointsReset = _allPointsReset;

    if (_history.isNotEmpty) {
      // Capture current state for redo
      _redoHistory.add(MatchState(
        p1Score: player1Score, p2Score: player2Score, p1Sets: player1Sets, p2Sets: player2Sets, isSetOver: isSetOver,
        pointHistory: List<int>.from(pointHistory), setSummaries: List<SetSummary>.from(setSummaries),
        p1TimeoutUsed: p1TimeoutUsed, p2TimeoutUsed: p2TimeoutUsed, firstServerOfMatch: firstServerOfMatch,
        firstServerOfSet: firstServerOfSet, firstReceiverOfSet: firstReceiverOfSet, p1OnLeft: p1OnLeftOfMatch,
        logs: List<MatchLogEntry>.from(logs), expediteActive: expediteActive, gameTimeSeconds: gameTimeSeconds,
        activeTimerSeconds: _activeTimerSeconds, activeTimerTitle: _activeTimerTitle,
      ));

      setState(() {
        final lastState = _history.removeLast();
        player1Score = lastState.p1Score; player2Score = lastState.p2Score; player1Sets = lastState.p1Sets; player2Sets = lastState.p2Sets; isSetOver = lastState.isSetOver; pointHistory = lastState.pointHistory; setSummaries = lastState.setSummaries;
        p1TimeoutUsed = lastState.p1TimeoutUsed;
        p2TimeoutUsed = lastState.p2TimeoutUsed;
        firstServerOfMatch = lastState.firstServerOfMatch;
        firstServerOfSet = lastState.firstServerOfSet;
        firstReceiverOfSet = lastState.firstReceiverOfSet;
        p1OnLeftOfMatch = lastState.p1OnLeft;
        logs = lastState.logs;
        expediteActive = lastState.expediteActive; gameTimeSeconds = lastState.gameTimeSeconds; _activeTimerSeconds = lastState.activeTimerSeconds; _activeTimerTitle = lastState.activeTimerTitle;
        _activeTimer?.cancel(); if (_activeTimerSeconds > 0) { _startMatchTimer(_activeTimerTitle, _activeTimerSeconds); }
        _checkMatchWinner();
      });
      _persistMatch();
    }

    if (wasAllPointsReset) {
      setState(() {
        firstServerOfMatch = 0;
        firstServerOfSet = 0;
        firstReceiverOfSet = 0;
      });
      _persistMatch();
      WidgetsBinding.instance.addPostFrameCallback((_) => _promptTossWinner());
    }
  }

  void _redo() {
    if (_redoHistory.isNotEmpty) {
      // Save current to history
      _history.add(MatchState(
        p1Score: player1Score, p2Score: player2Score, p1Sets: player1Sets, p2Sets: player2Sets, isSetOver: isSetOver,
        pointHistory: List<int>.from(pointHistory), setSummaries: List<SetSummary>.from(setSummaries),
        p1TimeoutUsed: p1TimeoutUsed, p2TimeoutUsed: p2TimeoutUsed, firstServerOfMatch: firstServerOfMatch,
        firstServerOfSet: firstServerOfSet, firstReceiverOfSet: firstReceiverOfSet, p1OnLeft: p1OnLeftOfMatch,
        logs: List<MatchLogEntry>.from(logs), expediteActive: expediteActive, gameTimeSeconds: gameTimeSeconds,
        activeTimerSeconds: _activeTimerSeconds, activeTimerTitle: _activeTimerTitle,
      ));

      setState(() {
        final nextState = _redoHistory.removeLast();
        player1Score = nextState.p1Score;
        player2Score = nextState.p2Score;
        player1Sets = nextState.p1Sets;
        player2Sets = nextState.p2Sets;
        isSetOver = nextState.isSetOver;
        pointHistory = nextState.pointHistory;
        setSummaries = nextState.setSummaries;
        p1TimeoutUsed = nextState.p1TimeoutUsed;
        p2TimeoutUsed = nextState.p2TimeoutUsed;
        firstServerOfMatch = nextState.firstServerOfMatch;
        firstServerOfSet = nextState.firstServerOfSet;
        firstReceiverOfSet = nextState.firstReceiverOfSet;
        p1OnLeftOfMatch = nextState.p1OnLeft;
        logs = nextState.logs;
        expediteActive = nextState.expediteActive;
        gameTimeSeconds = nextState.gameTimeSeconds;
        _activeTimerSeconds = nextState.activeTimerSeconds;
        _activeTimerTitle = nextState.activeTimerTitle;
        _activeTimer?.cancel();
        if (_activeTimerSeconds > 0) {
          _startMatchTimer(_activeTimerTitle, _activeTimerSeconds);
        }
        _checkMatchWinner();
      });
      _persistMatch();
    }
  }

  void _resetMatch() {
    _saveState();
    setState(() {
      player1Score = 0; player2Score = 0; player1Sets = 0; player2Sets = 0; isSetOver = false; isFinished = false; p1TimeoutUsed = false; p2TimeoutUsed = false; expediteActive = false; gameTimeSeconds = 0; pointHistory = []; setSummaries = []; logs = []; _activeTimerSeconds = 0; _activeTimerTitle = ''; _activeTimer?.cancel(); p1OnLeftOfMatch = Random().nextBool();
      WidgetsBinding.instance.addPostFrameCallback((_) => _promptTossWinner());
    });
    _persistMatch();
  }

  @override
  Widget build(BuildContext context) {
    final bool p1Won = player1Sets >= widget.setsToWin, p2Won = player2Sets >= widget.setsToWin;
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) { 
        ScaffoldMessenger.of(context).clearSnackBars();
        if (didPop && !isFinished) _persistMatch();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('Table Tennis Match'.tr),
          actions: [
            IconButton(
              icon: const Icon(Icons.info_outline),
              tooltip: 'Match Rules & Expedite Info',
              onPressed: () {
                showDialog(
                  context: context,
                  builder: (context) => _buildMatchRulesDialog(context),
                );
              },
            ),
            IconButton(onPressed: () { showModalBottomSheet(context: context, isScrollControlled: true, shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))), builder: (context) {
              List<SetSummary> allSets = List.from(setSummaries);
              if (pointHistory.isNotEmpty || player1Score > 0 || player2Score > 0) allSets.add(SetSummary(p1Score: player1Score, p2Score: player2Score, pointSequence: pointHistory, isExpediteSet: expediteActive, firstServer: firstServerOfSet, firstReceiver: firstReceiverOfSet));
              return MatchHistoryBottomSheet(allSets: allSets, logs: logs, p1Name: widget.p1Name, p2Name: widget.p2Name, p3Name: widget.p3Name, p4Name: widget.p4Name);
            }); }, icon: const Icon(Icons.history), tooltip: 'Point history'),
            IconButton(onPressed: (!_isHost || (_history.isEmpty && !_allPointsReset)) ? null : _undo, icon: const Icon(Icons.undo)),
            IconButton(onPressed: (!_isHost || _redoHistory.isEmpty) ? null : _redo, icon: const Icon(Icons.redo)),
            IconButton(onPressed: _isHost ? _resetMatch : null, icon: const Icon(Icons.refresh)),
            PopupMenuButton<String>(
              onSelected: (value) async {
                if (value == 'discard') {
                  bool? confirm = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: Text('Discard Match?'.tr),
                      content: Text('This will delete all match data. This action cannot be undone.'.tr),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel'.tr)),
                        TextButton(onPressed: () => Navigator.pop(context, true), child: Text('Discard'.tr, style: const TextStyle(color: Colors.red))),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    if (widget.matchId.isNotEmpty) {
                      await _authService.deleteActiveMatch(widget.matchId);
                    }
                    await _clearPersistedMatch();
                    if (!context.mounted) return;
                    Navigator.pop(context);
                  }
                } else if (value == 'forfeit') {
                  bool? confirm = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: Text('Forfeit Match?'.tr),
                      content: Text('You will be marked as forfeited and this match will end for everyone. This cannot be undone.'.tr),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel'.tr)),
                        TextButton(onPressed: () => Navigator.pop(context, true), child: Text('Forfeit'.tr, style: const TextStyle(color: Colors.red))),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    if (widget.matchId.isNotEmpty) {
                      await _authService.updateMatchStatus(widget.matchId, 'forfeited');
                    }
                    if (!context.mounted) return;
                    Navigator.pop(context);
                  }
                } else if (value == 'timeout1') {
                  if (!p1TimeoutUsed && _activeTimerSeconds == 0 && !isSetOver) {
                    _useTimeout(1);
                  }
                } else if (value == 'timeout2') {
                  if (!p2TimeoutUsed && _activeTimerSeconds == 0 && !isSetOver) {
                    _useTimeout(widget.isDoubles ? 3 : 2);
                  }
                }
              },
              itemBuilder: (context) => [
                if (_isHost)
                  PopupMenuItem(value: 'discard', child: Text('Discard Match'.tr, style: const TextStyle(color: Colors.red))),
                if (_isHost && !p1TimeoutUsed && !isFinished)
                  PopupMenuItem(value: 'timeout1', child: Text('${"Timeout".tr} (${widget.p1Name})')),
                if (_isHost && !p2TimeoutUsed && !isFinished)
                  PopupMenuItem(value: 'timeout2', child: Text('${"Timeout".tr} (${widget.isDoubles ? widget.p3Name : widget.p2Name})')),
                if (!_isHost)
                  PopupMenuItem(value: 'forfeit', child: Text('Forfeit Match'.tr, style: const TextStyle(color: Colors.red))),
              ],
            ),
          ],
        ),
        body: SingleChildScrollView(
          child: Column(children: [
            SuspensionBanner(logs: logs, isDoubles: widget.isDoubles, p1Name: widget.p1Name, p3Name: widget.p3Name),
            if (_activeTimerSeconds > 0) TimerBanner(title: _activeTimerTitle, seconds: _activeTimerSeconds, onSkip: _isHost ? _stopMatchTimer : null),
            if (expediteActive) const ExpediteBanner(),
            const SizedBox(height: 20),
            Text('Best of ${widget.setsToWin * 2 - 1} sets'.tr, style: const TextStyle(fontSize: 16, color: Colors.blue, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8.0), child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _buildTeamCol(1, p1Won, p1TimeoutUsed),
              _buildTeamCol(2, p2Won, p2TimeoutUsed),
            ])),
            const SizedBox(height: 30),
            if (isFinished || _isAnySuspended) ...[MatchStatsSummary(s1: _calculateStats(1), s2: _calculateStats(2)), const SizedBox(height: 20)],
            Padding(padding: const EdgeInsets.symmetric(horizontal: 40.0), child: ElevatedButton(
              onPressed: (isFinished || _isAnySuspended) ? () async { 
                await _recordMatchResult();
                if (widget.matchId.isNotEmpty && _isHost) {
                  await _authService.deleteActiveMatch(widget.matchId);
                }
                await _clearPersistedMatch(); 
                if (!context.mounted) return; 
                Navigator.pop(context); 
                ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(SnackBar(content: Text(_isAnySuspended ? 'Match concluded and saved.' : 'Match finished and saved successfully!')));
              } : null,
              style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(55), backgroundColor: (isFinished || _isAnySuspended) ? Colors.amber : Colors.grey.withValues(alpha: 0.1), disabledBackgroundColor: Colors.grey.withValues(alpha: 0.1), foregroundColor: Colors.white, disabledForegroundColor: Colors.white.withValues(alpha: 0.3), elevation: (isFinished || _isAnySuspended) ? 8 : 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
              child: Text((isFinished || _isAnySuspended) ? 'CONCLUDE MATCH'.tr : 'Finish Match'.tr, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, letterSpacing: (isFinished || _isAnySuspended) ? 1.2 : 0)),
            )),
            const SizedBox(height: 40),
          ]),
        ),
      ),
    );
  }

  Widget _buildMatchRulesDialog(BuildContext dialogContext) {
    return AlertDialog(
      title: Text('Match Rules & Expedite Info'.tr),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('General Scoring & Conduct'.tr, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            const SizedBox(height: 6),
            Text('• Game: First to 11 points (must win by 2 points).'.tr),
            Text('• Misconduct Cards: 1st Yellow = Warning, 2nd Yellow/Red = Fault + 1 point to opponent, 3rd = Fault + 2 points, 4th Red = Disqualification.'.tr),
            const SizedBox(height: 16),
            const Divider(),
            const SizedBox(height: 8),
            Text('Expedite System Rule'.tr, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.blue)),
            const SizedBox(height: 6),
            Text(
              'The Expedite System is an official ITTF rule designed to shorten overlong sets:\n\n'.tr +
              '• Automatic Activation: Automatically triggers if a set reaches 10 minutes (600s) of play and fewer than 18 total points have been scored.\n\n'.tr +
              '• Service Rotation: Once active, service changes after EVERY single point.\n\n'.tr +
              '• 13-Return Rule: The receiving player/pair wins the point if they successfully make 13 returns in a rally.'.tr,
              style: const TextStyle(fontSize: 13, height: 1.3),
            ),
            const SizedBox(height: 16),
            _ExpediteInfoWidget(
              isHost: _isHost,
              expediteActive: expediteActive,
              gameTimeSeconds: gameTimeSeconds,
              totalPoints: player1Score + player2Score,
              onForceExpedite: () {
                _activateExpedite();
                Navigator.pop(dialogContext);
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text('Close'.tr),
        ),
      ],
    );
  }

  Widget _buildTeamCol(int teamNum, bool hasWon, bool timeoutUsed) {
    int p1Num = teamNum == 1 ? 1 : (widget.isDoubles ? 3 : 2);
    final teamPenalties = logs.where((p) => p.type == 'penalty' && ((teamNum == 1 && (widget.isDoubles ? (p.playerNum == 1 || p.playerNum == 2) : p.playerNum == 1)) || (teamNum == 2 && (widget.isDoubles ? (p.playerNum == 3 || p.playerNum == 4) : p.playerNum == 2)))).toList();
    final String displayName1 = widget.isDoubles
        ? (teamNum == 1 ? widget.p1Name : widget.p3Name)
        : (teamNum == 1 ? widget.p1Name : widget.p2Name);
    final String displayName2 = widget.isDoubles
        ? (teamNum == 1 ? widget.p2Name : widget.p4Name)
        : '';

    return TeamColumn(
      teamNum: teamNum, score: teamNum == 1 ? player1Score : player2Score, sets: teamNum == 1 ? player1Sets : player2Sets, name1: displayName1, name2: displayName2, isDoubles: widget.isDoubles, hasWon: hasWon, isTimerRunning: _activeTimerSeconds > 0, isFinished: isFinished, isAnySuspended: _isAnySuspended, teamServing: widget.isDoubles ? (teamNum == 1 ? (_currentServer <= 2) : (_currentServer >= 3)) : (_currentServer == teamNum), playerSide: _getPlayerSide(p1Num), hasYellow: teamPenalties.isNotEmpty, hasRed: teamPenalties.length >= 2, isSuspended: teamPenalties.length >= 4, 
      onScoreTap: () => _updateScore(teamNum, 1), onYellowTap: () => _issuePenalty(p1Num, 'yellow'), onRedTap: () => _issuePenalty(p1Num, 'red'),
      isHost: _isHost,
      playerNameBuilder: (name, pNum, won) {
        bool isS = _currentServer == pNum; bool isR = _currentReceiver == pNum;
        return Text(name + (isS ? ' (S)' : isR ? ' (R)' : ''), textAlign: TextAlign.center, style: TextStyle(fontSize: 14, fontWeight: isS || isR ? FontWeight.bold : FontWeight.normal, color: isS ? Colors.white : isR ? Colors.blueAccent : (won ? Colors.amber : null)), overflow: TextOverflow.ellipsis);
      }
    );
  }
}

class _ExpediteInfoWidget extends StatefulWidget {
  final bool isHost;
  final bool expediteActive;
  final int gameTimeSeconds;
  final int totalPoints;
  final VoidCallback onForceExpedite;

  const _ExpediteInfoWidget({
    required this.isHost,
    required this.expediteActive,
    required this.gameTimeSeconds,
    required this.totalPoints,
    required this.onForceExpedite,
  });

  @override
  State<_ExpediteInfoWidget> createState() => _ExpediteInfoWidgetState();
}

class _ExpediteInfoWidgetState extends State<_ExpediteInfoWidget> {
  Timer? _timer;
  late int _currentGameTime;

  @override
  void initState() {
    super.initState();
    _currentGameTime = widget.gameTimeSeconds;
    if (!widget.expediteActive && widget.totalPoints < 18) {
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (mounted) {
          setState(() {
            _currentGameTime++;
          });
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = max(0, 600 - _currentGameTime);
    final min = remaining ~/ 60;
    final sec = remaining % 60;
    final timeStr = '${min.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.timer_outlined, color: Colors.blue, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Expedite System Status & Timer',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (widget.expediteActive)
            Row(
              children: [
                const Icon(Icons.bolt, color: Colors.orange, size: 18),
                const SizedBox(width: 6),
                Text('${'Status'.tr}: ${'ACTIVE ⚡'.tr}', style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
              ],
            )
          else if (widget.totalPoints >= 18)
            Text('Status: Exempt (18+ total points scored in this set)'.tr, style: const TextStyle(color: Colors.grey, fontSize: 12))
          else ...[
            Text('${'Countdown to Auto-Expedite'.tr}: $timeStr', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.blue)),
            const SizedBox(height: 4),
            Text('${'Current Set Duration'.tr}: ${_currentGameTime ~/ 60}:${(_currentGameTime % 60).toString().padLeft(2, '0')} / 10:00', style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
          if (widget.isHost && !widget.expediteActive) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.bolt),
                label: Text('Force Expedite System'.tr),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white,
                ),
                onPressed: widget.onForceExpedite,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
