import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Text sizes every non-visual screen is checked at: normal, Android's
/// largest font, and about the largest font plus display size (close to
/// iOS's largest accessibility size). Same values as NOTORYX Core.
const a11yTextScales = [1.0, 2.0, 3.12];

/// Phone widths, in logical pixels, the text sizes are checked at.
const a11yWidths = [320.0, 390.0];

/// Pumps [home] at [scale] times the normal text size on a [width] × 844
/// screen, and settles.
Future<void> pumpAtTextScale(
  WidgetTester tester,
  Widget home, {
  required double scale,
  double width = 390,
  List<LocalizationsDelegate<dynamic>> localizationsDelegates = const [],
  List<Locale> supportedLocales = const [Locale('en')],
}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: localizationsDelegates,
    supportedLocales: supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: home,
  ));
  await tester.pumpAndSettle();
}
