import 'dart:math';
import 'package:flutter/material.dart';
import 'package:aurum/settings.dart';
import 'package:aurum/auth_service.dart';
import 'package:aurum/new_match.dart';
import 'package:aurum/clubs.dart';
import 'package:aurum/tournaments.dart';
import 'package:aurum/rankings.dart';
import 'package:aurum/places.dart';
import 'package:aurum/main_shell.dart';
import 'package:aurum/quick_play.dart';
import 'package:aurum/language_service.dart';
import 'package:aurum/theme_service.dart';
import 'package:aurum/widgets/user_avatar.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:aurum/ui_helpers.dart';

class Home extends StatefulWidget {
  /// When hosted in [MainShell], switches bottom-nav tabs instead of pushing pages.
  final ValueChanged<int>? onSelectTab;

  const Home({super.key, this.onSelectTab});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final AuthService _authService = AuthService();
  late final int _quoteIndex;
  static const int _totalQuotes = 18;

  // ---------------------------------------------------------------------------
  // Quotes
  // ---------------------------------------------------------------------------

  /// Returns the quote; `{name}` marks where the display name goes so it can be accented.
  String _getQuote(int index) {
    switch (index) {
      case 0:
        return "${"Ready to make today count".tr}, {name}?";
      case 1:
        return "${"Small daily wins add up".tr}, {name}.";
      case 2:
        return "Focus on progress, not perfection.".tr;
      case 3:
        return "Your next personal best starts right now.".tr;
      case 4:
        return "${"Keep pushing your limits today".tr}, {name}.";
      case 5:
        return "Every match makes you sharper.".tr;
      case 6:
        return "${"Time to put in the work".tr}, {name}.";
      case 7:
        return "Stay sharp, stay hungry.".tr;
      case 8:
        return "Consistency is your superpower.".tr;
      case 9:
        return "${"One step closer to your goals".tr}, {name}.";
      case 10:
        return "${"Let's make today productive".tr}, {name}.";
      case 11:
        return "Trust the process and play your game.".tr;
      case 12:
        return "${"Discipline beats motivation".tr}, {name}.";
      case 13:
        return "Own your momentum today.".tr;
      case 14:
        return "${"Greatness is built one step at a time".tr}, {name}.";
      case 15:
        return "${"Keep moving forward".tr}, {name}.";
      case 16:
        return "Chasing excellence, one day at a time.".tr;
      case 17:
        return "${"Your potential is endless".tr}, {name}.";
      default:
        return "Focus on progress, not perfection.".tr;
    }
  }

  @override
  void initState() {
    super.initState();
    _initialSync();
    _quoteIndex = Random().nextInt(_totalQuotes);
    WidgetsBinding.instance.addPostFrameCallback((_) => _prewarmQuoteTranslations());
  }

  void _prewarmQuoteTranslations() {
    final lang = LanguageService().currentLocale.value.languageCode;
    if (lang == 'en') return;
    const phrases = [
      "Ready to make today count",
      "Small daily wins add up",
      "Focus on progress, not perfection.",
      "Your next personal best starts right now.",
      "Keep pushing your limits today",
      "Every match makes you sharper.",
      "Time to put in the work",
      "Stay sharp, stay hungry.",
      "Consistency is your superpower.",
      "One step closer to your goals",
      "Let's make today productive",
      "Trust the process and play your game.",
      "Discipline beats motivation",
      "Own your momentum today.",
      "Greatness is built one step at a time",
      "Keep moving forward",
      "Chasing excellence, one day at a time.",
      "Your potential is endless",
    ];
    for (final p in phrases) {
      p.tr;
    }
  }

  /// Switch to [tab] if we're inside the tab shell, otherwise push [page].
  void _go(int tab, Widget page) {
    final select = widget.onSelectTab;
    if (select != null) {
      select(tab);
    } else {
      UIHelpers.smoothPush(context, page);
    }
  }

  Future<void> _initialSync() async {
    final user = _authService.currentUser;
    if (user != null) {
      if (user.displayName == null || user.displayName!.isEmpty) {
        user.reload().then((_) {
          _authService.syncUserData(_authService.currentUser);
        }).catchError((e) {
          debugPrint("Error reloading user on startup: $e");
        });
      } else {
        _authService.syncUserData(user);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Palette
  // ---------------------------------------------------------------------------

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _accent => ThemeService().seedColor.value;
  Color get _surface => _isDark ? const Color(0xFF131313) : const Color(0xFFF3F3F4);
  Color get _surfaceHigh => _isDark ? const Color(0xFF1C1C1C) : Colors.white;
  Color get _hairline => _isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.05);
  Color get _text => _isDark ? Colors.white : const Color(0xFF111111);
  Color get _muted => _isDark ? Colors.white54 : Colors.black54;
  Color get _faint => _isDark ? Colors.white30 : Colors.black38;

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: LanguageService().appLanguageVersion,
      builder: (context, _, _) {
        return StreamBuilder<User?>(
          stream: _authService.userStream,
          initialData: _authService.currentUser,
          builder: (context, authSnap) {
            final user = authSnap.data;
            final uid = user?.uid;
            final displayName = user?.displayName?.isNotEmpty == true
                ? user!.displayName!
                : (user?.email?.split('@').first ?? 'Player');

            return Scaffold(
              body: SafeArea(
                bottom: false,
                child: StreamBuilder<DocumentSnapshot>(
                  stream: uid != null
                      ? FirebaseFirestore.instance.collection('users').doc(uid).snapshots()
                      : const Stream.empty(),
                  builder: (context, userSnap) {
                    final userData = (userSnap.data?.data() as Map<String, dynamic>?) ?? {};
                    final String? clubId =
                        userData['ownedClubId'] ?? userData['joinedClubId'] ?? userData['selectedClubId'];
                    final hasClub = clubId != null && clubId.isNotEmpty;

                    return ListView(
                      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
                      children: [
                        Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildTopBar(uid, displayName),
                                const SizedBox(height: 28),
                                _buildGreeting(displayName),
                                const SizedBox(height: 26),
                                _buildMatchHero(),
                                const SizedBox(height: 28),
                                if (hasClub)
                                  _ClubData(
                                    clubId: clubId,
                                    currentUid: uid,
                                    builder: (data) => _buildClubContent(data),
                                  )
                                else
                                  _buildClubContent(null),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            );
          },
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Top bar
  // ---------------------------------------------------------------------------

  Widget _buildTopBar(String? uid, String displayName) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: _accent, width: 2),
          ),
          child: UserAvatar(uid: uid, username: displayName, radius: 22),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Welcome back,'.tr, style: TextStyle(fontSize: 13, color: _muted)),
              const SizedBox(height: 1),
              Text(
                displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: _accent),
              ),
            ],
          ),
        ),
        StreamBuilder<QuerySnapshot>(
          stream: _authService.incomingFriendRequests,
          builder: (context, snapshot) {
            final hasRequests = snapshot.hasData && snapshot.data!.docs.isNotEmpty;
            return _circleButton(
              icon: Icons.settings_outlined,
              badge: hasRequests,
              onTap: () => UIHelpers.smoothPush(context, const SettingsPage()),
            );
          },
        ),
      ],
    );
  }

  Widget _circleButton({required IconData icon, required VoidCallback onTap, bool badge = false}) {
    return Material(
      color: _surface,
      shape: CircleBorder(side: BorderSide(color: _hairline)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () {
          UIHelpers.hapticTap();
          onTap();
        },
        child: SizedBox(
          width: 48,
          height: 48,
          child: Stack(alignment: Alignment.center, children: [
            Icon(icon, size: 22, color: _text),
            if (badge)
              Positioned(
                top: 12,
                right: 12,
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: _accent,
                    shape: BoxShape.circle,
                    border: Border.all(color: _surface, width: 1.5),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Greeting
  // ---------------------------------------------------------------------------

  Widget _buildGreeting(String displayName) {
    final quote = _getQuote(_quoteIndex);
    final style = TextStyle(
      fontSize: 32,
      height: 1.12,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.9,
      color: _text,
    );

    // Accent the player's name, or the last word if the quote has no name.
    final List<InlineSpan> spans;
    if (quote.contains('{name}')) {
      final parts = quote.split('{name}');
      spans = [
        TextSpan(text: parts.first),
        TextSpan(text: displayName, style: TextStyle(color: _accent)),
        TextSpan(text: parts.length > 1 ? parts[1] : ''),
      ];
    } else {
      final trimmed = quote.trimRight();
      final idx = trimmed.lastIndexOf(' ');
      spans = idx == -1
          ? [TextSpan(text: trimmed, style: TextStyle(color: _accent))]
          : [
              TextSpan(text: trimmed.substring(0, idx + 1)),
              TextSpan(text: trimmed.substring(idx + 1), style: TextStyle(color: _accent)),
            ];
    }

    return Text.rich(TextSpan(style: style, children: spans));
  }

  // ---------------------------------------------------------------------------
  // Hero: Quick match
  // ---------------------------------------------------------------------------

  Widget _buildMatchHero() {
    return StreamBuilder<QuerySnapshot>(
      stream: _authService.myActiveMatches,
      builder: (context, snap) {
        final active = snap.hasData && snap.data!.docs.isNotEmpty;
        // No live match → straight into Quick Play (fastest path). Active match → resume it.
        void open() => active
            ? _go(AppTab.match, const NewMatch())
            : UIHelpers.smoothPush(context, const QuickPlaySetupPage());

        return PressableCard(
          onTap: () {
            UIHelpers.hapticDoublePulse();
            open();
          },
          child: Container(
            height: 210,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(32),
              color: const Color(0xFF151515),
              border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
              boxShadow: [
                BoxShadow(
                  color: _accent.withValues(alpha: _isDark ? 0.18 : 0.25),
                  blurRadius: 30,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: Stack(children: [
              // Accent glow
              Positioned(
                top: -90,
                right: -60,
                child: Container(
                  width: 280,
                  height: 280,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(colors: [
                      _accent.withValues(alpha: 0.55),
                      _accent.withValues(alpha: 0),
                    ]),
                  ),
                ),
              ),
              // Big watermark icon
              Positioned(
                right: 18,
                top: 22,
                child: Transform.rotate(
                  angle: -0.25,
                  child: Icon(Icons.sports_tennis_rounded, size: 110, color: Colors.white.withValues(alpha: 0.9)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _liveChip(active),
                    const SizedBox(height: 12),
                    Text(
                      (active ? 'Match in\nprogress' : 'Instant\nMatch').tr,
                      style: const TextStyle(
                        fontSize: 28,
                        height: 1.05,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.6,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    _heroPill(
                      title: (active ? 'Resume match' : 'Quick Play').tr,
                      subtitle: (active ? 'Pick up where you left off' : 'Two names, tap to score — no setup').tr,
                    ),
                  ],
                ),
              ),
            ]),
          ),
        );
      },
    );
  }

  Widget _liveChip(bool active) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (active) const _PulseDot(color: Color(0xFF4ADE80)) else Icon(Icons.bolt_rounded, size: 14, color: _accent),
        const SizedBox(width: 6),
        Text(
          (active ? 'LIVE' : 'QUICK MATCH').tr,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Colors.white),
        ),
      ]),
    );
  }

  Widget _heroPill({required String title, required String subtitle}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(40),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _accent,
            boxShadow: [BoxShadow(color: _accent.withValues(alpha: 0.5), blurRadius: 14)],
          ),
          child: const Icon(Icons.arrow_forward_rounded, color: Colors.white),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Colors.white)),
            Text(subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white54)),
          ]),
        ),
        const Icon(Icons.chevron_right_rounded, color: Colors.white54),
      ]),
    );
  }

  // ---------------------------------------------------------------------------
  // Club stats + tiles
  // ---------------------------------------------------------------------------

  Widget _buildClubContent(_ClubSnapshot? club) {
    final hasClub = club != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle('Your Stats', actionLabel: 'Rankings', onAction: () => _go(AppTab.rankings, const RankingsPage())),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _statTile(Icons.emoji_events_outlined, hasClub && club.myRank > 0 ? '#${club.myRank}' : '—', 'Rank')),
          const SizedBox(width: 10),
          Expanded(child: _statTile(Icons.bolt_rounded, hasClub ? '${club.myPoints}' : '—', 'Points')),
          const SizedBox(width: 10),
          Expanded(child: _statTile(Icons.groups_outlined, hasClub ? '${club.members.length}' : '—', 'Members')),
        ]),
        const SizedBox(height: 28),
        _sectionTitle('Explore'),
        const SizedBox(height: 12),
        LayoutBuilder(builder: (context, c) {
          const gap = 12.0;
          final w = (c.maxWidth - gap) / 2;
          final tiles = [
            _leaderboardTile(club),
            _clubTile(club),
            _tournamentsTile(club),
            _placesTile(),
          ];
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: tiles.map((t) => SizedBox(width: w, height: 196, child: t)).toList(),
          );
        }),
      ],
    );
  }

  Widget _sectionTitle(String title, {String? actionLabel, VoidCallback? onAction}) {
    return Row(children: [
      Text(title.tr, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.3, color: _text)),
      const Spacer(),
      if (actionLabel != null)
        GestureDetector(
          onTap: () {
            UIHelpers.hapticTap();
            onAction?.call();
          },
          child: Text(actionLabel.tr, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _accent)),
        ),
    ]);
  }

  Widget _statTile(IconData icon, String value, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _hairline),
      ),
      child: Column(children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(shape: BoxShape.circle, color: _accent.withValues(alpha: 0.15)),
          child: Icon(icon, size: 18, color: _accent),
        ),
        const SizedBox(height: 10),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: -0.5, color: _text)),
        ),
        const SizedBox(height: 2),
        Text(label.tr, style: TextStyle(fontSize: 11.5, color: _muted, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  /// Generic explore tile: icon + arrow on top, big value + unit, label and footer.
  Widget _tile({
    required IconData icon,
    required String value,
    required String unit,
    required String label,
    required VoidCallback onTap,
    Widget? footer,
  }) {
    return PressableCard(
      onTap: () {
        UIHelpers.hapticDoublePulse();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: _surface,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: _hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(shape: BoxShape.circle, color: _accent),
                child: Icon(icon, color: Colors.white, size: 20),
              ),
              const Spacer(),
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(shape: BoxShape.circle, color: _surfaceHigh, border: Border.all(color: _hairline)),
                child: Icon(Icons.arrow_outward_rounded, size: 17, color: _muted),
              ),
            ]),
            const Spacer(),
            Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
              Flexible(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, letterSpacing: -1, color: _text),
                ),
              ),
              const SizedBox(width: 5),
              Text(unit.tr, style: TextStyle(fontSize: 12, color: _faint, fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 2),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: _text)),
            if (footer != null) ...[const SizedBox(height: 8), footer],
          ],
        ),
      ),
    );
  }

  Widget _footerText(String text) => Text(text.tr,
      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: _muted));

  Widget _leaderboardTile(_ClubSnapshot? club) {
    void open() => _go(AppTab.rankings, const RankingsPage());
    if (club == null || club.members.isEmpty) {
      return _tile(
        icon: Icons.leaderboard_rounded,
        value: '—',
        unit: 'Rank',
        label: 'Leaderboard'.tr,
        footer: _footerText(club == null ? 'Join a club to compete' : 'No ranked members yet'),
        onTap: open,
      );
    }
    final leader = club.members.first;
    final leaderName = leader['username'] ?? leader['displayName'] ?? 'Player';
    return _tile(
      icon: Icons.leaderboard_rounded,
      value: club.myRank > 0 ? '#${club.myRank}' : '—',
      unit: 'of ${club.members.length}',
      label: 'Leaderboard'.tr,
      footer: Row(children: [
        Icon(Icons.workspace_premium_rounded, size: 14, color: _accent),
        const SizedBox(width: 4),
        Expanded(child: _footerText('$leaderName leads')),
      ]),
      onTap: open,
    );
  }

  Widget _clubTile(_ClubSnapshot? club) {
    void open() => _go(AppTab.clubs, const ClubsPage());
    if (club == null) {
      return _tile(
        icon: Icons.groups_rounded,
        value: '0',
        unit: 'Clubs',
        label: 'Clubs'.tr,
        footer: _footerText('Join or create a club'),
        onTap: open,
      );
    }
    return _tile(
      icon: Icons.groups_rounded,
      value: '${club.members.length}',
      unit: club.members.length == 1 ? 'Member' : 'Members',
      label: club.name,
      footer: _footerText(club.sport),
      onTap: open,
    );
  }

  Widget _tournamentsTile(_ClubSnapshot? club) {
    void open() => UIHelpers.smoothPush(context, TournamentsPage());
    if (club == null) {
      return _tile(
        icon: Icons.military_tech_rounded,
        value: '0',
        unit: 'Events',
        label: 'Tournaments'.tr,
        footer: _footerText('Join a club to view'),
        onTap: open,
      );
    }
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance.collection('clubs').doc(club.id).collection('tournaments').snapshots(),
      builder: (context, snap) {
        int live = 0, upcoming = 0, finished = 0;
        String? featured;
        for (final doc in snap.data?.docs ?? const <QueryDocumentSnapshot>[]) {
          final d = doc.data() as Map<String, dynamic>;
          final status = (d['status'] ?? 'upcoming').toString().toLowerCase();
          if (status == 'active' || status == 'playing' || status == 'in_progress') {
            live++;
            featured ??= d['name'];
          } else if (status == 'completed' || status == 'finished') {
            finished++;
          } else {
            upcoming++;
          }
        }
        final total = live + upcoming + finished;

        Widget footer;
        if (live > 0) {
          footer = Row(children: [
            const _PulseDot(color: Color(0xFFEF4444)),
            const SizedBox(width: 6),
            Expanded(child: _footerText(featured ?? 'Live now')),
          ]);
        } else if (upcoming > 0) {
          footer = _footerText('$upcoming upcoming');
        } else {
          footer = _footerText(total == 0 ? 'No tournaments yet' : 'All finished');
        }

        return _tile(
          icon: Icons.military_tech_rounded,
          value: '$total',
          unit: total == 1 ? 'Event' : 'Events',
          label: 'Tournaments'.tr,
          footer: footer,
          onTap: open,
        );
      },
    );
  }

  Widget _placesTile() {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance.collection(kPlacesCollection).limit(500).snapshots(),
      builder: (context, snap) {
        final count = snap.data?.docs.length ?? 0;
        return _tile(
          icon: Icons.place_rounded,
          value: count == 0 ? 'Find' : '$count',
          unit: count == 0 ? 'tables' : (count == 1 ? 'Spot' : 'Spots'),
          label: 'Places to Play'.tr,
          footer: _footerText('GPS picks near you'),
          onTap: () => _go(AppTab.places, const PlacesPage()),
        );
      },
    );
  }
}

// =============================================================================
// Club data loader
// =============================================================================

class _ClubSnapshot {
  final String id;
  final String name;
  final String sport;
  final List<Map<String, dynamic>> members; // sorted by points, desc
  final int myRank; // 0 if not ranked
  final int myPoints;
  _ClubSnapshot(this.id, this.name, this.sport, this.members, this.myRank, this.myPoints);
}

/// Streams the club doc + ranked members once and hands a combined snapshot to [builder].
class _ClubData extends StatelessWidget {
  final String clubId;
  final String? currentUid;
  final Widget Function(_ClubSnapshot data) builder;
  const _ClubData({required this.clubId, required this.currentUid, required this.builder});

  @override
  Widget build(BuildContext context) {
    final clubRef = FirebaseFirestore.instance.collection('clubs').doc(clubId);
    return StreamBuilder<DocumentSnapshot>(
      stream: clubRef.snapshots(),
      builder: (context, clubSnap) {
        final clubData = (clubSnap.data?.data() as Map<String, dynamic>?) ?? {};
        return StreamBuilder<QuerySnapshot>(
          stream: clubRef.collection('members').orderBy('points_open_singles', descending: true).snapshots(),
          builder: (context, membersSnap) {
            final docs = membersSnap.data?.docs ?? const <QueryDocumentSnapshot>[];
            final members = <Map<String, dynamic>>[];
            int myRank = 0, myPoints = 0;
            for (int i = 0; i < docs.length; i++) {
              final d = docs[i].data() as Map<String, dynamic>;
              members.add(d);
              final uId = d['uid'] ?? docs[i].id;
              if (myRank == 0 && (uId == currentUid || docs[i].id == currentUid)) {
                myRank = i + 1;
                myPoints = (d['points_open_singles'] as num?)?.toInt() ?? 0;
              }
            }
            return builder(_ClubSnapshot(
              clubId,
              (clubData['name'] ?? 'Club').toString(),
              (clubData['sport'] ?? 'Multi-sport').toString(),
              members,
              myRank,
              myPoints,
            ));
          },
        );
      },
    );
  }
}

// =============================================================================
// Small animated pieces
// =============================================================================

class _PulseDot extends StatefulWidget {
  final Color color;
  const _PulseDot({required this.color});

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 14,
      height: 14,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => Stack(alignment: Alignment.center, children: [
          Container(
            width: 6 + 8 * _c.value,
            height: 6 + 8 * _c.value,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.color.withValues(alpha: 0.45 * (1 - _c.value)),
            ),
          ),
          Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color)),
        ]),
      ),
    );
  }
}
