import 'package:flutter/material.dart';

import 'package:aurum/language_service.dart';

/// Stored values for ITTF team formats (saved as the tournament's `teamMatchSystem`).
const String kIttfChampionships = 'ITTF Championships (Best-of-5)';
const String kIttfMixedTeamWorldCup2026 = 'ITTF Mixed Team World Cup (2026)';

/// Whether a detailed rules sheet exists for [system].
bool hasTeamFormatRules(String? system) =>
    system == kIttfChampionships || system == kIttfMixedTeamWorldCup2026;

// =============================================================================
// Playable tie engines & roster rules
// =============================================================================

/// How a team tie is played for a given system.
enum TieKind {
  /// Captains designate A/B/C vs X/Y/Z; individual matches are best-of-5; first to N match wins.
  abc,

  /// 2026 Mixed Team World Cup: coin toss, gendered lineup, 3 games per match, first to 8 games.
  mixedWorldCup,

  /// No interactive engine yet — record the overall tie result directly.
  unsupported,
}

TieKind tieKindFor(String? system) {
  if (system == null) return TieKind.unsupported;
  if (system == kIttfMixedTeamWorldCup2026) return TieKind.mixedWorldCup;
  if (system == kIttfChampionships ||
      system.startsWith('Olympic') ||
      system.startsWith('Swaythling') ||
      system.startsWith('Corbillon') ||
      system.startsWith('3-Match Club')) {
    return TieKind.abc;
  }
  return TieKind.unsupported;
}

/// Match wins needed to take an A/B/C-style tie.
int tieTargetWins(String system) => system.startsWith('3-Match') ? 2 : 3;

/// Games needed to win a Mixed Team World Cup tie.
const int kMixedWorldCupTargetGames = 8;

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
    case TieKind.abc:
      return system!.startsWith('3-Match')
          ? const RosterRule(min: 2, max: 5)
          : const RosterRule(min: 3, max: 5);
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
        child: system == kIttfMixedTeamWorldCup2026 ? const _MixedWorldCupRules() : const _ChampionshipsRules(),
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

  const _RulesTable({
    required this.headers,
    required this.rows,
    required this.columnWidths,
    this.scrollable = false,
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
        ...rows.map((r) => TableRow(children: r.map((c) => cell(c)).toList())),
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
