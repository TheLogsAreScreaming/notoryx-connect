import 'package:bastion/services/bastion_backdrop.dart';
import 'package:bastion/theme/holiday_scene.dart';
import 'package:bastion/theme/notoryx_theme.dart';
import 'package:bastion/theme/nx_backdrop.dart';
import 'package:bastion/theme/nx_themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pump(WidgetTester tester, BastionTheme theme, NxScene scene) => tester.pumpWidget(
        MaterialApp(
          theme: NotoryxTheme.fromPalette(theme.palette),
          home: NxBackdropLayer(key: ValueKey((theme, scene)), style: const BackdropStyle(), scene: scene),
        ),
      );

  testWidgets('only the Holiday theme shows the characters, and not behind Home', (tester) async {
    for (final theme in BastionTheme.values) {
      for (final scene in NxScene.values) {
        await pump(tester, theme, scene);
        await tester.pumpAndSettle();
        final shown = theme == BastionTheme.holiday && scene != NxScene.home;
        expect(find.byType(Image), shown ? findsOneWidget : findsNothing, reason: '${theme.id} $scene');
      }
    }
    expect(tester.takeException(), isNull);
  });

  test('the picture is bundled', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect((await rootBundle.load(HolidayScene.asset)).lengthInBytes, isPositive);
  });
}
