import 'package:flutter/material.dart';

import 'package:aurum/language_service.dart';

/// Stored values for ITTF team formats (saved as the tournament's `teamMatchSystem`).
const String kIttfChampionships = 'ITTF Championships (Best-of-5)';
const String kIttfMixedTeamWorldCup2026 = 'ITTF Mixed Team World Cup (2026)';
const String kFourSinglesOneDoubles = '4 Singles + 1 Doubles (Best of 5)';
const String kFiveSingles = '5 Singles (Best of 5)';
const String kSixSinglesOneDoubles = '6 Singles + 1 Doubles (Best of 7)';
const String kNineSingles = '9 Singles (Best of 9)';
const String kMltt = 'MLTT (21 Team Points)';

/// The comparison formats shown in the "Team Formats" overview table.
const List<String> kOverviewFormats = [
  kFourSinglesOneDoubles,
  kFiveSingles,
  kSixSinglesOneDoubles,
  kNineSingles,
  kIttfMixedTeamWorldCup2026,
  kMltt,
];

/// Whether a detailed rules sheet exists for [system].
bool hasTeamFormatRules(String? system) => system == kIttfChampionships || kOverviewFormats.contains(system);

// =============================================================================
// Playable tie engines & roster rules
// =============================================================================

/// How a team tie is played for a given system.
enum TieKind {
  /// Captains designate A/B/C vs X/Y/Z; individual matches are best-of-5; first to N match wins.
  abc,

  /// 2026 Mixed Team World Cup: coin toss, gendered lineup, 3 games per match, first to 8 games.
  mixedWorldCup,

  /// MLTT: 5 three-game matchups (1 team point per game, golden point at 10–10)
  /// + a Golden Game to 21 worth 6 team points. 21 points available; 11 wins.
  mltt,

  /// No interactive engine yet — record the overall tie result directly.
  unsupported,
}

TieKind tieKindFor(String? system) {
  if (system == null) return TieKind.unsupported;
  if (system == kIttfMixedTeamWorldCup2026) return TieKind.mixedWorldCup;
  if (system == kMltt) return TieKind.mltt;
  if (system == kIttfChampionships ||
      system == kFourSinglesOneDoubles ||
      system == kFiveSingles ||
      system == kSixSinglesOneDoubles ||
      system == kNineSingles ||
      system.startsWith('Olympic') ||
      system.startsWith('Swaythling') ||
      system.startsWith('Corbillon') ||
      system.startsWith('3-Match Club')) {
    return TieKind.abc;
  }
  return TieKind.unsupported;
}

/// Match wins needed to take an A/B/C-style tie.
int tieTargetWins(String system) {
  if (system.startsWith('3-Match')) return 2;
  if (system == kSixSinglesOneDoubles) return 4;
  if (system == kNineSingles) return 5;
  return 3;
}

/// Games needed to win a Mixed Team World Cup tie.
const int kMixedWorldCupTargetGames = 8;

/// MLTT: 21 team points available (15 games + 6 for the Golden Game); 11 clinches.
const int kMlttTotalPoints = 21;
const int kMlttTargetPoints = 11;
const int kMlttGoldenGamePoints = 6;
const int kMlttGoldenGameTo = 21;

class RosterRule {
  final int min;
  final int max;
  final int minMen;
  final int minWomen;
  const RosterRule({required this.min, required this.max, this.minMen = 0, this.minWomen = 0});

  String describe() {
    final parts = <String>['$min–$max players'];
    if (minMen > 0) parts.add('at least $minMen men');
    if (minWomen > 0) parts.add('at least $minWomen women');
    return parts.join(', ');
  }
}

RosterRule rosterRuleFor(String? system) {
  switch (tieKindFor(system)) {
    case TieKind.mixedWorldCup:
      // XD (1M+1F), MS, WS, MD (2M), WD (2F); max two individual matches each and
      // XD players can't play singles → 2 men + 2 women is the minimum.
      return const RosterRule(min: 4, max: 8, minMen: 2, minWomen: 2);
    case TieKind.mltt:
      return const RosterRule(min: 5, max: 10);
    case TieKind.abc:
      if (system!.startsWith('3-Match')) return const RosterRule(min: 2, max: 5);
      if (system == kFourSinglesOneDoubles) return const RosterRule(min: 2, max: 4);
      if (system == kFiveSingles || system == kNineSingles) return const RosterRule(min: 3, max: 4);
      return const RosterRule(min: 3, max: 5);
    case TieKind.unsupported:
      return const RosterRule(min: 2, max: 8);
  }
}

/// Returns an error message if [roster] doesn't satisfy [system]'s rules, else null.
/// Each roster entry is `{uid, username, gender}`.
String? validateRoster(String? system, List<Map<String, dynamic>> roster) {
  final rule = rosterRuleFor(system);
  if (roster.length < rule.min) return 'A team needs at least ${rule.min} players for this format.';
  if (roster.length > rule.max) return 'A team can have at most ${rule.max} players for this format.';
  final men = roster.where((p) => p['gender'] == 'Male').length;
  final women = roster.where((p) => p['gender'] == 'Female').length;
  if (men < rule.minMen) return 'This format needs at least ${rule.minMen} men on each team.';
  if (women < rule.minWomen) return 'This format needs at least ${rule.minWomen} women on each team.';
  return null;
}

/// Small "View rules" link shown under the format dropdown / on tournament details.
class TeamFormatRulesButton extends StatelessWidget {
  final String system;
  const TeamFormatRulesButton({super.key, required this.system});

  @override
  Widget build(BuildContext context) {
    if (!hasTeamFormatRules(system)) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => showTeamFormatRules(context, system),
        icon: const Icon(Icons.menu_book_rounded, size: 18),
        label: Text('View format rules & order of play'.tr),
      ),
    );
  }
}

/// Opens a bottom sheet with the full rules for [system].
void showTeamFormatRules(BuildContext context, String system) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.88),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: switch (system) {
          kIttfChampionships => const _ChampionshipsRules(),
          kIttfMixedTeamWorldCup2026 => const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [_MixedWorldCupRules(), SizedBox(height: 28), _FormatsOverview(selected: kIttfMixedTeamWorldCup2026)],
            ),
          _ => _FormatRules(system: system),
        },
      ),
    ),
  );
}

// =============================================================================
// ITTF Championships — Best-of-5
// =============================================================================

class _ChampionshipsRules extends StatelessWidget {
  const _ChampionshipsRules();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(context, 'ITTF Championships', 'Best-of-5 Order of Play (Standard)'),
        const SizedBox(height: 16),
        _bullet('First team to 3 match wins takes the tie, and play stops immediately once a team reaches 3 wins.'),
        _bullet('Individual matches are typically best-of-five games (first to 11 points, win by two).'),
        const SizedBox(height: 20),
        _sectionHeading(context, 'Order of Play'),
        const SizedBox(height: 10),
        _RulesTable(
          headers: const ['Match', 'Lineup Pairing', 'Notes'],
          columnWidths: const {0: FixedColumnWidth(64), 1: FixedColumnWidth(120), 2: FlexColumnWidth()},
          rows: const [
            ['1', 'A vs. X', 'Players A and B play up to two singles matches each; C plays once'],
            ['2', 'B vs. Y', 'Standard order under ITTF Regulation 3.7.6'],
            ['3', 'C vs. Z', '—'],
            ['4', 'A vs. Y', 'Played only if the tie is not yet decided at 3–0'],
            ['5', 'B vs. X', 'Decider if tied 2–2'],
          ],
        ),
      ],
    );
  }
}

// =============================================================================
// ITTF Mixed Team World Cup — 2026
// =============================================================================

class _MixedWorldCupRules extends StatelessWidget {
  const _MixedWorldCupRules();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(context, 'ITTF Mixed Team World Cup', '2026 Format'),
        const SizedBox(height: 16),
        _RulesTable(
          headers: const ['Event', 'Team Type', 'Match Structure', 'Winning Condition'],
          columnWidths: const {
            0: FixedColumnWidth(150),
            1: FixedColumnWidth(110),
            2: FixedColumnWidth(230),
            3: FixedColumnWidth(160),
          },
          scrollable: true,
          rows: const [
            [
              'ITTF Mixed Team World Cup',
              'Mixed squad',
              'Mixed doubles, singles, and doubles sets (3 games per individual match)',
              'First team to win 8 total games',
            ],
          ],
        ),
        const SizedBox(height: 16),
        _callout(
          context,
          Icons.toll_rounded,
          'Yes, there is a coin flip in the 2026 ITTF Mixed Team World Cup format. A coin toss decides whether '
          "women's singles or men's singles goes first after the opening mixed doubles match, setting the order "
          'for both the singles and doubles matches that follow.',
        ),
        const SizedBox(height: 20),
        _sectionHeading(context, 'Match Format & Coin Toss'),
        const SizedBox(height: 8),
        _bullet('First team to 8 games: Each team tie consists of individual contests played over three games each, '
            'and the first team to reach eight games wins.'),
        _bullet("Coin toss impact: Mixed doubles always opens the tie. Winning the coin toss lets a team choose whether "
            "the women's or men's match comes next, which also determines the order of the two gender-specific "
            'doubles matches later in the tie.'),
        _bullet('Player limits: A player can compete in at most two individual matches per tie, and anyone who plays '
            'mixed doubles cannot play in the subsequent singles matches.'),
        const SizedBox(height: 20),
        _sectionHeading(context, 'Match Order Options (2026 Format)'),
        const SizedBox(height: 10),
        _RulesTable(
          headers: const ['Toss Choice', '1st Match', '2nd Match', '3rd Match', '4th Match', '5th Match'],
          columnWidths: const {
            0: FixedColumnWidth(120),
            1: FixedColumnWidth(120),
            2: FixedColumnWidth(130),
            3: FixedColumnWidth(130),
            4: FixedColumnWidth(130),
            5: FixedColumnWidth(130),
          },
          scrollable: true,
          rows: const [
            ["Women's first", 'Mixed Doubles', "Women's Singles", "Men's Singles", "Women's Doubles", "Men's Doubles"],
            ["Men's first", 'Mixed Doubles', "Men's Singles", "Women's Singles", "Men's Doubles", "Women's Doubles"],
          ],
        ),
      ],
    );
  }
}

// =============================================================================
// Generic formats (overview table + order of play)
// =============================================================================

/// Rows of the team-format comparison table: format, matchups/scoring, size, best for.
const Map<String, List<String>> _overviewRows = {
  kFourSinglesOneDoubles: [
    '4 Singles + 1 Doubles (Best of 5)',
    'Four singles and one doubles match (best-of-5 games to 11); first to 3 wins.',
    '2–4 players',
    'Olympics and standard team events',
  ],
  kFiveSingles: [
    '5 Singles (Best of 5)',
    'Five singles matches; first to 3 match wins.',
    '3 players',
    'Club ties and straightforward 3-player lineups',
  ],
  kSixSinglesOneDoubles: [
    '6 Singles + 1 Doubles (Best of 7)',
    'Six singles and one doubles match; first to 4 match wins.',
    '3–5 players',
    'Deeper rosters and club leagues',
  ],
  kNineSingles: [
    '9 Singles (Best of 9)',
    'Nine singles matches; first to 5 match wins.',
    '3 players',
    'Classic Swaythling-style team play',
  ],
  kIttfMixedTeamWorldCup2026: [
    'Mixed Team (Race to 8 Games)',
    'Individual 3-game matches across mixed doubles, singles, and doubles; first to 8 total games wins.',
    'Mixed-gender squad',
    'ITTF Mixed Team World Cup',
  ],
  kMltt: [
    'MLTT (21 Team Points)',
    'Stage One has 5 matchups (3 games to 11 each; 10–10 Golden Point); Stage Two is a rotating 5-player Golden Game to 21 points worth 6 team points.',
    '5+ players',
    'Fast-paced pro league matches',
  ],
};

/// Order of play shown in each format's rules sheet.
const Map<String, List<List<String>>> _orderOfPlay = {
  kFourSinglesOneDoubles: [
    ['1', 'B & C vs Y & Z', 'Doubles (3-player teams). 2-player teams: A vs X'],
    ['2', 'A vs X', '2-player teams: B vs Y'],
    ['3', 'C vs Z', '2-player teams: A & B vs X & Y (doubles)'],
    ['4', 'A vs Y', '—'],
    ['5', 'B vs X', 'Decider if tied 2–2'],
  ],
  kFiveSingles: [
    ['1', 'A vs X', '—'],
    ['2', 'B vs Y', '—'],
    ['3', 'C vs Z', '—'],
    ['4', 'A vs Y', 'Played only if not decided at 3–0'],
    ['5', 'B vs X', 'Decider if tied 2–2'],
  ],
  kSixSinglesOneDoubles: [
    ['1', 'A vs X', '—'],
    ['2', 'B vs Y', '—'],
    ['3', 'C vs Z', '—'],
    ['4', 'Doubles', 'Any two nominated players per team'],
    ['5', 'A vs Y', '—'],
    ['6', 'B vs Z', '—'],
    ['7', 'C vs X', 'Decider if tied 3–3'],
  ],
  kNineSingles: [
    ['1', 'A vs X', '—'],
    ['2', 'B vs Y', '—'],
    ['3', 'C vs Z', '—'],
    ['4', 'B vs X', '—'],
    ['5', 'A vs Z', '—'],
    ['6', 'C vs Y', '—'],
    ['7', 'B vs Z', '—'],
    ['8', 'C vs X', '—'],
    ['9', 'A vs Y', 'Decider if tied 4–4'],
  ],
  kMltt: [
    ['1', 'Singles', 'Stage One · 3 games, 1 team point per game'],
    ['2', 'Singles', 'Stage One'],
    ['3', 'Doubles', 'Stage One'],
    ['4', 'Singles', 'Stage One'],
    ['5', 'Singles', 'Stage One'],
    ['GG', 'Golden Game', 'Stage Two · rotating 5 players, first to 21 points → 6 team points'],
  ],
};

class _FormatRules extends StatelessWidget {
  final String system;
  const _FormatRules({required this.system});

  @override
  Widget build(BuildContext context) {
    final row = _overviewRows[system];
    final order = _orderOfPlay[system] ?? const [];
    final isMltt = system == kMltt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(context, row?[0] ?? system, row?[3] ?? ''),
        const SizedBox(height: 16),
        if (row != null) _bullet(row[1]),
        if (row != null) _bullet('${"Typical team size".tr}: ${row[2].tr}'),
        if (isMltt) ...[
          _bullet('Every Stage One game counts: each game won is worth 1 team point (15 available). At 10–10 the next point wins the game (Golden Point).'),
          _bullet('Stage Two Golden Game: a single race to 21 points with players rotating; the winner earns 6 team points.'),
          _bullet('21 team points are available, so the first team to 11 clinches the match.'),
        ] else
          _bullet('Individual matches are best-of-five games (first to 11 points, win by two), and play stops as soon as a team clinches the tie.'),
        if (order.isNotEmpty) ...[
          const SizedBox(height: 20),
          _sectionHeading(context, 'Order of Play'),
          const SizedBox(height: 10),
          _RulesTable(
            headers: const ['Match', 'Lineup Pairing', 'Notes'],
            columnWidths: const {0: FixedColumnWidth(64), 1: FixedColumnWidth(130), 2: FlexColumnWidth()},
            rows: order,
          ),
        ],
        const SizedBox(height: 28),
        _FormatsOverview(selected: system),
      ],
    );
  }
}

/// The full comparison table of team formats, highlighting [selected].
class _FormatsOverview extends StatelessWidget {
  final String selected;
  const _FormatsOverview({required this.selected});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeading(context, 'All Team Formats'),
        const SizedBox(height: 10),
        _RulesTable(
          headers: const ['Format', 'Matchups / Scoring', 'Typical Team Size', 'Best For'],
          columnWidths: const {
            0: FixedColumnWidth(170),
            1: FixedColumnWidth(300),
            2: FixedColumnWidth(130),
            3: FixedColumnWidth(190),
          },
          scrollable: true,
          highlightRow: kOverviewFormats.indexOf(selected),
          rows: kOverviewFormats.map((f) => _overviewRows[f]!).toList(),
        ),
      ],
    );
  }
}

// =============================================================================
// Shared pieces
// =============================================================================

Widget _title(BuildContext context, String title, String subtitle) {
  final accent = Theme.of(context).colorScheme.primary;
  return Row(children: [
    Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(color: accent.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(14)),
      child: Icon(Icons.groups_rounded, color: accent),
    ),
    const SizedBox(width: 14),
    Expanded(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title.tr, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        Text(subtitle.tr, style: TextStyle(fontSize: 13, color: Theme.of(context).hintColor)),
      ]),
    ),
  ]);
}

Widget _sectionHeading(BuildContext context, String text) =>
    Text(text.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800));

Widget _bullet(String text) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(
        padding: EdgeInsets.only(top: 1, right: 8),
        child: Text('•', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      ),
      Expanded(child: Text(text.tr, style: const TextStyle(fontSize: 14, height: 1.45))),
    ]),
  );
}

Widget _callout(BuildContext context, IconData icon, String text) {
  final accent = Theme.of(context).colorScheme.primary;
  return Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: accent.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: accent.withValues(alpha: 0.3)),
    ),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 20, color: accent),
      const SizedBox(width: 10),
      Expanded(child: Text(text.tr, style: const TextStyle(fontSize: 13.5, height: 1.45))),
    ]),
  );
}

class _RulesTable extends StatelessWidget {
  final List<String> headers;
  final List<List<String>> rows;
  final Map<int, TableColumnWidth> columnWidths;
  final bool scrollable;
  final int highlightRow;

  const _RulesTable({
    required this.headers,
    required this.rows,
    required this.columnWidths,
    this.scrollable = false,
    this.highlightRow = -1,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? Colors.white12 : Colors.black12;
    final headerBg = Theme.of(context).colorScheme.primary.withValues(alpha: 0.12);

    Widget cell(String text, {bool header = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Text(
            text.tr,
            style: TextStyle(fontSize: 13, fontWeight: header ? FontWeight.w800 : FontWeight.w500, height: 1.35),
          ),
        );

    final table = Table(
      columnWidths: columnWidths,
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      border: TableBorder.symmetric(inside: BorderSide(color: border)),
      children: [
        TableRow(
          decoration: BoxDecoration(color: headerBg),
          children: headers.map((h) => cell(h, header: true)).toList(),
        ),
        ...rows.asMap().entries.map((e) => TableRow(
              decoration: e.key == highlightRow
                  ? BoxDecoration(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.07))
                  : null,
              children: e.value.map((c) => cell(c, header: e.key == highlightRow && c == e.value.first)).toList(),
            )),
      ],
    );

    final framed = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: table,
    );

    if (!scrollable) return framed;
    return SingleChildScrollView(scrollDirection: Axis.horizontal, child: framed);
  }
}
