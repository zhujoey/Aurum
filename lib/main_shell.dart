import 'package:flutter/material.dart';

import 'package:aurum/clubs.dart';
import 'package:aurum/home.dart';
import 'package:aurum/language_service.dart';
import 'package:aurum/new_match.dart';
import 'package:aurum/places.dart';
import 'package:aurum/rankings.dart';
import 'package:aurum/theme_service.dart';
import 'package:aurum/ui_helpers.dart';

/// Tab indices, so other screens can switch tabs by name.
class AppTab {
  static const home = 0;
  static const rankings = 1;
  static const match = 2;
  static const places = 3;
  static const clubs = 4;
}

/// Root screen after login: keeps each tab alive and shows a floating pill nav bar.
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = AppTab.home;

  /// Tabs are built lazily the first time they're opened (so e.g. the Places
  /// GPS permission prompt doesn't appear on app launch), then kept alive.
  final Set<int> _visited = {AppTab.home};

  void _select(int i) {
    if (i == _index) return;
    UIHelpers.hapticTick();
    setState(() {
      _index = i;
      _visited.add(i);
    });
  }

  Widget _page(int i) {
    if (!_visited.contains(i)) return const SizedBox.shrink();
    switch (i) {
      case AppTab.home:
        return Home(onSelectTab: _select);
      case AppTab.rankings:
        return const RankingsPage();
      case AppTab.match:
        return const NewMatch();
      case AppTab.places:
        return const PlacesPage();
      case AppTab.clubs:
        return const ClubsPage();
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    // Android back: return to Home before leaving the app.
    return PopScope(
      canPop: _index == AppTab.home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(AppTab.home);
      },
      child: Scaffold(
        body: IndexedStack(
          index: _index,
          children: List.generate(5, _page),
        ),
        bottomNavigationBar: _FloatingNavBar(index: _index, onSelect: _select),
      ),
    );
  }
}

class _NavItem {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  const _NavItem(this.icon, this.activeIcon, this.label);
}

class _FloatingNavBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onSelect;
  const _FloatingNavBar({required this.index, required this.onSelect});

  static const _items = [
    _NavItem(Icons.home_outlined, Icons.home_rounded, 'Home'),
    _NavItem(Icons.leaderboard_outlined, Icons.leaderboard_rounded, 'Rankings'),
    _NavItem(Icons.add_rounded, Icons.add_rounded, 'Match'),
    _NavItem(Icons.place_outlined, Icons.place_rounded, 'Places'),
    _NavItem(Icons.groups_outlined, Icons.groups_rounded, 'Clubs'),
  ];

  @override
  Widget build(BuildContext context) {
    final accent = ThemeService().seedColor.value;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Container(
              height: 66,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF111111),
                borderRadius: BorderRadius.circular(34),
                border: Border.all(color: Colors.white.withValues(alpha: isDark ? 0.08 : 0.0)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.25),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Row(
                children: List.generate(_items.length, (i) {
                  final item = _items[i];
                  final selected = i == index;
                  return Expanded(
                    child: i == AppTab.match
                        ? _centerButton(item, selected, accent, () => onSelect(i))
                        : _tabButton(item, selected, accent, () => onSelect(i)),
                  );
                }),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabButton(_NavItem item, bool selected, Color accent, VoidCallback onTap) {
    return Semantics(
      selected: selected,
      button: true,
      label: item.label.tr,
      child: Tooltip(
        message: item.label.tr,
        child: InkResponse(
          onTap: onTap,
          radius: 28,
          highlightColor: Colors.transparent,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
                child: Icon(
                  selected ? item.activeIcon : item.icon,
                  key: ValueKey(selected),
                  size: 25,
                  color: selected ? Colors.white : Colors.white.withValues(alpha: 0.45),
                ),
              ),
              const SizedBox(height: 5),
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeOutCubic,
                width: selected ? 16 : 0,
                height: 3,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _centerButton(_NavItem item, bool selected, Color accent, VoidCallback onTap) {
    return Semantics(
      selected: selected,
      button: true,
      label: item.label.tr,
      child: Tooltip(
        message: 'New match'.tr,
        child: Center(
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? Colors.white : accent,
                boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.55), blurRadius: selected ? 6 : 16)],
              ),
              child: Icon(item.icon, size: 28, color: selected ? accent : Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}
