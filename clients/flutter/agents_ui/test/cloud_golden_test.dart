import 'dart:io';

import 'package:agents_deck_ui/agents_deck_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The cloud page at a tablet's and a phone's size, with the real fonts
/// (layout review, like agents_golden_test.dart):
///   flutter test --update-goldens test/cloud_golden_test.dart
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final (family, file) in [
      ('RobotoMono', 'RobotoMono.ttf'),
      ('ShareTechMono', 'ShareTechMono-Regular.ttf'),
    ]) {
      final data = File('fonts/$file').readAsBytesSync();
      final loader = FontLoader('packages/agents_deck_ui/$family')
        ..addFont(Future.value(ByteData.view(data.buffer)));
      await loader.load();
    }
  });

  Future<FakeAgentsSource> pumpPage(
    WidgetTester tester, {
    DeckCloud? cloud,
    Size size = const Size(820, 1100),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final source = FakeAgentsSource.demo()..cloudState = cloud;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: DeckHud.bg),
        home: Scaffold(body: CloudPage(source: source)),
      ),
    );
    await tester.pump();
    await tester.pump();
    return source;
  }

  testWidgets('cloud page on a tablet', skip: !autoUpdateGoldenFiles, (
    tester,
  ) async {
    await pumpPage(tester);
    await expectLater(
      find.byType(CloudPage),
      matchesGoldenFile('goldens/cloud-tablet.png'),
    );
  });

  testWidgets('cloud page on a phone', skip: !autoUpdateGoldenFiles, (
    tester,
  ) async {
    await pumpPage(tester, size: const Size(390, 844));
    await expectLater(
      find.byType(CloudPage),
      matchesGoldenFile('goldens/cloud-phone.png'),
    );
  });

  testWidgets('cloud page with no host', skip: !autoUpdateGoldenFiles, (
    tester,
  ) async {
    await pumpPage(tester, cloud: const DeckCloud());
    await expectLater(
      find.byType(CloudPage),
      matchesGoldenFile('goldens/cloud-unset.png'),
    );
  });

  testWidgets('writing a line to a session', skip: !autoUpdateGoldenFiles, (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('cloud-0')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('cloud-send-text')),
      'run the billing suite again',
    );
    await tester.pump();
    await expectLater(
      find.byType(CloudPage),
      matchesGoldenFile('goldens/cloud-send.png'),
    );
  });
}
