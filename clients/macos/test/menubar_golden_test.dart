import 'dart:io';

import 'package:agents_deck_menubar/main.dart';
import 'package:agents_deck_ui/agents_deck_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() async {
    for (final (family, file) in [
      ('RobotoMono', 'RobotoMono.ttf'),
      ('ShareTechMono', 'ShareTechMono-Regular.ttf'),
    ]) {
      final data = File('../flutter/agents_ui/fonts/$file').readAsBytesSync();
      await (FontLoader(
        'packages/agents_deck_ui/$family',
      )..addFont(Future.value(ByteData.view(data.buffer)))).load();
    }
  });

  testWidgets('the deck at menu bar size', skip: !autoUpdateGoldenFiles, (
    tester,
  ) async {
    tester.view.physicalSize = const Size(
      880,
      880,
    ); // 440 pt on a Retina screen
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MenuBarDeck(
        source: FakeAgentsSource.demo(),
        visible: ValueNotifier(true),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(MenuBarDeck),
      matchesGoldenFile('goldens/menubar.png'),
    );
  });

  // The two pages past the deck's own, which the menu bar window has to draw
  // at its fixed 720 rather than at the window's size.
  for (final (name, golden) in [
    ('artifacts', 'menubar-artifacts'),
    ('cloud', 'menubar-cloud'),
  ]) {
    testWidgets('$golden at menu bar size', skip: !autoUpdateGoldenFiles, (
      tester,
    ) async {
      tester.view.physicalSize = const Size(880, 880);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MenuBarDeck(
          source: FakeAgentsSource.demo(),
          visible: ValueNotifier(true),
        ),
      );
      await tester.pump();
      // Page right until the one named is on screen: the deck's own pages
      // come first, then these.
      for (var i = 0; i < 6 && find.text(name).evaluate().isEmpty; i++) {
        await tester.drag(
          find.byKey(const Key('agents-pages')),
          const Offset(-600, 0),
        );
        await tester.pumpAndSettle();
      }
      expect(find.text(name), findsOneWidget);
      await expectLater(
        find.byType(MenuBarDeck),
        matchesGoldenFile('goldens/$golden.png'),
      );
    });
  }

  for (final (title, golden) in [
    ('checkout-api', 'menubar-card'),
    ('infra-network', 'menubar-permission'),
  ]) {
    testWidgets('$golden at menu bar size', skip: !autoUpdateGoldenFiles, (
      tester,
    ) async {
      tester.view.physicalSize = const Size(880, 880);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MenuBarDeck(
          source: FakeAgentsSource.demo(),
          visible: ValueNotifier(true),
        ),
      );
      await tester.pump();
      await tester.tap(find.text(title));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      await expectLater(
        find.byType(MenuBarDeck),
        matchesGoldenFile('goldens/$golden.png'),
      );
    });
  }

  testWidgets(
    'add-a-session picker at menu bar size',
    skip: !autoUpdateGoldenFiles,
    (tester) async {
      tester.view.physicalSize = const Size(880, 880);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MenuBarDeck(
          source: FakeAgentsSource.demo(),
          visible: ValueNotifier(true),
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(AgentsEmptyTile).first);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      await expectLater(
        find.byType(MenuBarDeck),
        matchesGoldenFile('goldens/menubar-picker.png'),
      );
    },
  );
}
