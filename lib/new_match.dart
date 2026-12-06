import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:aurum/auth_service.dart';
import 'package:aurum/widgets/active_match_banner.dart';
import 'table_tennis/tt_setup.dart';
import 'badminton/badminton_setup.dart';
import 'tennis/tennis_setup.dart';
import 'pickleball/pickleball_setup.dart';
import 'package:aurum/ui_helpers.dart';
import 'package:aurum/language_service.dart';
import 'package:aurum/quick_play.dart';

class NewMatch extends StatelessWidget {
  const NewMatch({super.key});

  @override
  Widget build(BuildContext context) {
    final AuthService authService = AuthService();

    return StreamBuilder<QuerySnapshot>(
      stream: authService.myActiveMatches,
      builder: (context, snapshot) {
        final bool hasActiveMatch = snapshot.hasData && snapshot.data!.docs.isNotEmpty;

        return Scaffold(
          appBar: AppBar(
            title: Text('Select Sport'.tr),
          ),
          body: Column(
            children: [
              if (hasActiveMatch)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                  child: ActiveMatchBanner(matchDoc: snapshot.data!.docs.first),
                ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16.0),
                  children: [
                    _buildQuickPlayCard(context),
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 12, left: 4),
                      child: Text(
                        'Full match (official rules, invites & stats)'.tr,
                        style: TextStyle(fontWeight: FontWeight.w700, color: Theme.of(context).hintColor),
                      ),
                    ),
                    _buildSportCard(
                      context,
                      'Table Tennis',
                      UIHelpers.getSportIconWidget('Table Tennis', size: 40, color: hasActiveMatch ? Colors.grey : Colors.blue),
                      hasActiveMatch 
                        ? null 
                        : () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const TableTennisSetup()),
                            );
                          },
                    ),
                    _buildSportCard(
                      context,
                      'Badminton',
                      UIHelpers.getSportIconWidget('Badminton', size: 40, color: hasActiveMatch ? Colors.grey : Colors.green),
                      hasActiveMatch 
                        ? null 
                        : () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const BadmintonSetup()),
                            );
                          },
                    ),
                    _buildSportCard(
                      context,
                      'Tennis',
                      UIHelpers.getSportIconWidget('Tennis', size: 40, color: hasActiveMatch ? Colors.grey : Colors.orange),
                      hasActiveMatch 
                        ? null 
                        : () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const TennisSetup()),
                            );
                          },
                    ),
                    _buildSportCard(
                      context,
                      'Pickleball',
                      UIHelpers.getSportIconWidget('Pickleball', size: 40, color: hasActiveMatch ? Colors.grey : Colors.purple),
                      hasActiveMatch 
                        ? null 
                        : () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const PickleballSetup()),
                            );
                          },
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildQuickPlayCard(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return PressableCard(
      onTap: () {
        UIHelpers.hapticDoublePulse();
        Navigator.push(context, MaterialPageRoute(builder: (_) => const QuickPlaySetupPage()));
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [accent, Color.lerp(accent, Colors.black, 0.45)!],
          ),
        ),
        child: Row(children: [
          const Icon(Icons.bolt_rounded, color: Colors.white, size: 40),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Quick Play'.tr,
                  style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
              const SizedBox(height: 2),
              Text('Two names, tap to score. No sign-in, no setup.'.tr,
                  style: const TextStyle(color: Colors.white70, fontSize: 13)),
            ]),
          ),
          const Icon(Icons.arrow_forward_rounded, color: Colors.white),
        ]),
      ),
    );
  }

  Widget _buildSportCard(BuildContext context, String title, Widget iconWidget, VoidCallback? onTap) {
    final bool isDisabled = onTap == null;
    final cardWidget = Card(
      elevation: isDisabled ? 1 : 4,
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        leading: iconWidget,
        title: Text(
          title.tr,
          style: TextStyle(
            fontSize: 18, 
            fontWeight: FontWeight.bold,
            color: isDisabled ? Colors.grey : null,
          ),
        ),
        trailing: Icon(Icons.arrow_forward_ios, color: isDisabled ? Colors.grey : null),
        onTap: null,
        enabled: !isDisabled,
      ),
    );

    if (isDisabled) {
      return cardWidget;
    }

    return PressableCard(
      onTap: () {
        UIHelpers.hapticTap();
        onTap();
      },
      child: cardWidget,
    );
  }
}
