import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/ui/widgets/lock_me_in_card.dart';

void main() {
  Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('Lock me in fires on one tap and can be hidden', (tester) async {
    var locks = 0;
    var dismissed = false;
    await tester.pumpWidget(host(LockMeInCard(
      vehicleName: 'Corolla',
      unlockedAt: DateTime(2026, 12, 20, 22, 5),
      walkAwayRelockOn: true,
      onLock: () => locks++,
      onDismiss: () => dismissed = true,
    )));

    expect(find.text('Corolla unlocked at 22:05'), findsOneWidget);
    expect(find.textContaining('relocks by itself'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lock_me_in_button')));
    expect(locks, 1);

    await tester.tap(find.byTooltip('Hide'));
    expect(dismissed, isTrue);
  });

  testWidgets('button is disabled while a command is running', (tester) async {
    var locks = 0;
    await tester.pumpWidget(host(LockMeInCard(
      vehicleName: 'Corolla',
      unlockedAt: DateTime(2026, 12, 20, 22, 5),
      busy: true,
      onLock: () => locks++,
      onDismiss: () {},
    )));
    await tester.tap(find.byKey(const ValueKey('lock_me_in_button')));
    expect(locks, 0);
    expect(find.textContaining('relocks by itself'), findsNothing);
  });
}
