import 'package:agents_deck_ui/agents_deck_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The page on a screen of [size], with whatever the source answers.
Future<FakeAgentsSource> _pump(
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
      theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: DeckHud.bg),
      home: Scaffold(body: CloudPage(source: source)),
    ),
  );
  // The page asks the deck as it opens; the answer lands a frame later.
  await tester.pump();
  await tester.pump();
  return source;
}

void main() {
  testWidgets('no host set up: the page says where to set one up', (
    tester,
  ) async {
    await _pump(tester, cloud: const DeckCloud());
    expect(find.byKey(const Key('cloud-unset')), findsOneWidget);
    expect(find.text('no host yet'), findsOneWidget);
    expect(find.textContaining('Settings, then Cloud.'), findsOneWidget);
    expect(find.byKey(const Key('cloud-grid')), findsNothing);
  });

  testWidgets('a host with nothing chosen points back at the Mac', (
    tester,
  ) async {
    await _pump(
      tester,
      cloud: const DeckCloud(
        configured: true,
        host: 'codebox',
        connection: 'online',
      ),
    );
    expect(find.byKey(const Key('cloud-empty')), findsOneWidget);
    expect(find.text('nothing chosen yet'), findsOneWidget);
    expect(find.text('codebox · connected'), findsOneWidget);
  });

  testWidgets('a host that is not answering says so, not "nothing chosen"', (
    tester,
  ) async {
    await _pump(
      tester,
      cloud: const DeckCloud(
        configured: true,
        host: 'codebox',
        connection: 'offline',
      ),
    );
    expect(find.text('codebox · not answering'), findsOneWidget);
    expect(find.text('codebox is not answering'), findsOneWidget);
    expect(find.text('nothing chosen yet'), findsNothing);
  });

  testWidgets('the chosen sessions are tiles of the deck\'s own grid', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byKey(const Key('cloud-grid')), findsOneWidget);
    expect(find.byKey(const Key('cloud-0')), findsOneWidget);
    expect(find.byKey(const Key('cloud-2')), findsOneWidget);
    // Four across and four down on a tablet, so the three sessions leave
    // thirteen cells empty rather than stretching to fill the page.
    expect(find.byKey(const Key('cloud-empty-cell')), findsNWidgets(13));
  });

  testWidgets('a phone draws three across, a tablet four', (tester) async {
    await _pump(tester, size: const Size(390, 844));
    final phone = tester.element(find.byKey(const Key('cloud-page')));
    expect(cloudShapeFor(phone).columns, 3);
    await tester.binding.setSurfaceSize(const Size(820, 1100));
    await _pump(tester);
    final tablet = tester.element(find.byKey(const Key('cloud-page')));
    expect(cloudShapeFor(tablet).columns, 4);
    addTearDown(() => tester.binding.setSurfaceSize(null));
  });

  testWidgets('tapping a session queues a line on it', (tester) async {
    final source = await _pump(tester);
    await tester.tap(find.byKey(const Key('cloud-0')));
    await tester.pump();
    expect(find.byKey(const Key('cloud-send')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('cloud-send-text')),
      'run the billing suite again',
    );
    await tester.tap(find.byKey(const Key('cloud-send-go')));
    await tester.pump();
    await tester.pump();

    final sent = source.calls.where((c) => c.$1 == 'sendCloud').toList();
    expect(sent, hasLength(1));
    expect(sent.single.$3, {'text': 'run the billing suite again'});
    expect(
      find.byKey(const Key('cloud-send')),
      findsNothing,
      reason: 'the sheet closes once the line is away',
    );
  });

  testWidgets('a refused send keeps the sheet and says why', (tester) async {
    final source = await _pump(tester);
    source.cloudResult = const AgentsResult(
      AgentsResultKind.conflict,
      'choose this session on the Mac',
    );
    await tester.tap(find.byKey(const Key('cloud-0')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('cloud-send-text')), 'hello');
    await tester.tap(find.byKey(const Key('cloud-send-go')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('cloud-send')), findsOneWidget);
    expect(find.text('choose this session on the Mac'), findsOneWidget);
  });
}
