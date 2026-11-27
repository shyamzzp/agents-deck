// agents deck on iPhone and iPad.
//
// The deck is the shared package (`agents_deck_ui`), the same one the desk
// panel and the menu bar app draw. What differs here is only how the device
// reaches the service: not the daemon's unix socket, which a phone cannot
// open, but the network listener (`deviceAddr`, :7341) over HTTPS with the
// deck's own CA pinned -- the path the panel already uses, so
// `HttpAgentsClient` needs nothing new.
//
// Pairing is the bundle `agentctl pair <name> --bundle agents.json` writes:
// the deck's CA, this device's certificate and its key. It is kept in the
// app's Documents directory, found with path_provider: iOS does not put HOME
// in the environment the way a desktop does, so the directory has to be asked
// for rather than assembled. `docs/phone.md` sets out a stronger
// scheme -- a QR code, a key made in the Secure Enclave, a CSR -- which keeps
// the key off disk entirely; this takes the bundle route first because the
// server side of it is already built.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:agents_deck_ui/agents_deck_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'deck_ear.dart';
import 'dictate_sheet.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DeckApp());
}

/// Where the pairing bundle lives, inside the app's own container.
Future<String> configPath() async =>
    '${(await getApplicationDocumentsDirectory()).path}/${AgentsConfig.fileName}';

/// The loader [HttpAgentsClient] calls on every reconnect, so a bundle
/// replaced while the app runs is picked up. It has to be synchronous, hence
/// the resolved path rather than another lookup.
(AgentsConfig?, String?) Function() bundleLoader(String path) =>
    () => AgentsConfig.load(env: const {}, paths: [path]);

/// What the config page remembers, beside the bundle.
const _settingsFile = 'settings.json';


Future<DeckLayout> loadLayout(String docs) async {
  try {
    return DeckLayout.fromJson(
      jsonDecode(await File('$docs/$_settingsFile').readAsString()),
    );
  } catch (_) {
    return const DeckLayout(); // not written yet, or unreadable
  }
}

Future<void> saveLayout(String docs, DeckLayout layout) async {
  final f = File('$docs/$_settingsFile');
  await f.parent.create(recursive: true);
  await f.writeAsString(jsonEncode(layout.toJson()));
}

class DeckApp extends StatefulWidget {
  const DeckApp({super.key});

  @override
  State<DeckApp> createState() => _DeckAppState();
}

class _DeckAppState extends State<DeckApp> {
  AgentsSource? _source;
  String? _path;
  String? _docs;
  String? _reason;
  bool _looked = false;
  DeckLayout _layout = const DeckLayout();

  /// Someone waiting on what is being said: a new task spoken into an empty
  /// cell of a card's quick list. The deck asks for it, the sheet fills it.
  Completer<String?>? _speaking;

  /// The agent being spoken to, while the dictation sheet is open.
  Agent? _dictating;

  /// The phone's ear, for speaking to an agent from the "Needs you" screen.
  /// One for the app: only one callout is open at a time.
  final _ear = PhoneEar();

  /// Whether this device has anything to buzz with. An iPad has no Taptic
  /// Engine of any kind, so a page of haptics switches there is a page of
  /// promises nothing keeps: the settings leave the section out, and nothing
  /// asks the platform to buzz. Null until the device has answered.
  bool? _canBuzz;

  /// Watches for the app coming back to the front: a deck set up on the Mac
  /// while the phone was in a pocket should be the deck it is drawn in when
  /// it comes out of one.
  AppLifecycleListener? _life;

  /// The same object as [_source], kept typed so the link can be woken on
  /// resume (the interface has no say over the connection).
  HttpAgentsClient? _client;

  /// Whether the link was up last time we looked, so the layout is asked for
  /// again when it comes back rather than on every snapshot.
  bool _linked = false;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onResume: () {
        // Back from a pocket: the socket the system suspended is dead at the
        // other end, so try again now instead of waiting out the watchdog.
        _client?.nudge();
        unawaited(_follow());
      },
    );
    unawaited(_check());
    unawaited(_askBuzz());
  }

  @override
  void dispose() {
    _life?.dispose();
    _source?.snapshot.removeListener(_onLink);
    super.dispose();
  }

  /// The event stream came up: ask for this screen's deck. Settings on the
  /// Mac does not push anything, so a reconnect is when a change lands.
  void _onLink() {
    final up = _source?.snapshot.value.link == AgentsLink.connected;
    if (up && !_linked) unawaited(_follow());
    _linked = up;
  }

  /// Asks the device whether it can buzz (ios/Runner/Buzz.swift). A platform
  /// that does not answer is taken as one that cannot: the switches are
  /// hidden rather than shown over nothing.
  Future<void> _askBuzz() async {
    var can = false;
    try {
      can =
          await const MethodChannel(
            'deck/buzz',
          ).invokeMethod<bool>('supported') ??
          false;
    } on PlatformException {
      can = false;
    } on MissingPluginException {
      can = false;
    }
    if (!mounted) return;
    setState(() => _canBuzz = can);
    _applyHaptics();
  }

  /// Puts the kept haptics into the package, which starts off silent: the
  /// file is read at launch and nothing was telling [Haptics] about it, so
  /// the deck stayed quiet until the switch was turned off and on again.
  ///
  /// A device with no Taptic Engine stays quiet whatever the file says.
  void _applyHaptics() {
    final kept = _layout.haptics;
    Haptics.settings = kept.copyWith(on: kept.on && (_canBuzz ?? true));
  }

  /// Reads the bundle before connecting, so an unpaired app shows the pairing
  /// screen rather than a deck that can never arrive.
  Future<void> _check() async {
    final docs = _docs ?? (await getApplicationDocumentsDirectory()).path;
    final path = '$docs/${AgentsConfig.fileName}';
    final layout = await loadLayout(docs);
    // Before the first frame: the deck should open in the chosen colours
    // rather than flash the stock ones on the way to them.
    DeckHud.apply(await deckTheme(layout.theme));
    final (cfg, why) = AgentsConfig.load(env: const {}, paths: [path]);
    if (!mounted) return;
    // What the deck feels like, as it was left: before the first frame, so
    // the first tap of the session buzzes like every one after it.
    _layout = layout;
    _applyHaptics();
    setState(() {
      _docs = docs;
      _path = path;
      _layout = layout;
      _reason = why;
      _looked = true;
      if (cfg != null) {
        if (_source == null) {
          final client = HttpAgentsClient(loadConfig: bundleLoader(path));
          _source = _client = client;
          client.snapshot.addListener(_onLink);
          unawaited(_follow());
        }
      }
    });
  }

  /// Which kind of thing the artifacts page is showing. This is a filter on
  /// a page rather than a setting, so it stays on the device and is kept in
  /// the cache file beside the deck the Mac sent.
  Future<void> _setArtifactKind(String kind) async {
    final docs = _docs;
    final next = _layout.withArtifactKind(kind);
    setState(() => _layout = next);
    if (docs != null) await saveLayout(docs, next);
  }

  /// Asks the Mac for this screen's deck and draws it. The Mac keeps one per
  /// paired device, so what comes back is this phone's or this tablet's, not
  /// a deck shared between them.
  ///
  /// Nothing here writes one: a screen is set up in Settings on the Mac. The
  /// answer is cached so the deck opens in the right shape before the service
  /// has been reached, and so an unreachable Mac leaves the screen as it was
  /// rather than snapping back to a default.
  Future<void> _follow() async {
    final source = _source;
    final docs = _docs;
    if (source == null) return;
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    final short = math.min(size.width, size.height).round();
    var sent = await source.layout(short);
    if (sent == null || !mounted) return;
    // This screen kept its own deck before they lived on the Mac, and the
    // Mac holds none for it: hand it over rather than lose it. It is taken
    // once; after that the Mac is where this screen is set up.
    if (!sent.stored && _layout != const DeckLayout()) {
      final form = short < 600 ? 'phone' : 'tablet';
      if ((await source.seedLayout(_layout, form)).isOk) {
        sent = _layout;
      }
      if (!mounted) return;
    }
    // The filter on the artifacts page belongs to the device, so what the
    // Mac sends never takes it away.
    final next = sent.withArtifactKind(_layout.artifactKind);
    if (next.theme != _layout.theme) DeckHud.apply(await deckTheme(next.theme));
    if (!mounted) return;
    setState(() => _layout = next);
    _applyHaptics();
    if (docs != null) await saveLayout(docs, next);
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final dictating = _dictating;
    return WidgetsApp(
      color: DeckHud.accent,
      debugShowCheckedModeBanner: false,
      builder: (context, _) => ColoredBox(
        color: DeckHud.bg,
        child: Stack(
          children: [
            SafeArea(
              child: switch ((source, _looked)) {
                // backButton: false. Dragging the card to the right goes back
                // (agent_detail's own gesture), so the "<" was only taking 63
                // points of a 357 point row off "focus terminal".
                //
                // 5x5 rather than the panel's 4x4: a tablet has the room for 25
                // agents at once, and paging through a long deck four at a time is
                // the thing that wears thin on a screen you hold. The cost is that
                // pages no longer begin where the panel's do, since a slot's page
                // is its number over the page size.
                (final AgentsSource s, _) => AgentsApp(
                  source: s,
                  backButton: false,
                  // The usage line follows the Mac's "Report usage from
                  // every Claude session": turning that off clears it from
                  // the phone too, not only from Claude's own settings.
                  usageFollowsSetting: true,
                  // On the tablet the card's two actions ride beside the
                  // agent's name rather than at the foot of a tall card.
                  headerActions: true,
                  pageShapes: _layout.pageShapes,
                  attentionShape: _layout.attentionShape,
                  contextRingWidth: _layout.ring,
                  pageTitles: _layout.titles,
                  // Held on the "Needs you" screen: speak the answer. The sheet
                  // opens over the deck rather than as a route, since this app
                  // has no navigator of its own.
                  // Holding an agent there speaks into a callout beside its
                  // tile (the deck draws it); the sheet is only for a task
                  // spoken into a card's empty cell.
                  ear: _ear,
                  // Holding an empty cell of a card's quick list: the phone
                  // listens, and the card keeps what was said as a task in
                  // that cell, named by the service in its own short way.
                  onSpeakTask: (agent) {
                    final waiting = Completer<String?>();
                    setState(() {
                      _speaking = waiting;
                      _dictating = agent;
                    });
                    return waiting.future;
                  },
                  // Past the deck's own pages, at the far end: what the
                  // agents made, which opens on the Mac when tapped.
                  trailingPages: [
                    ArtifactsPage(
                      source: s,
                      kind: _layout.artifactKind,
                      onKind: _setArtifactKind,
                    ),
                    // Past what the agents made: what is running on the
                    // computer the Mac watches over SSH. The host and which
                    // sessions belong here are chosen on the Mac.
                    CloudPage(source: s),
                  ],
                ),
                // Until the directory has been asked for there is nothing to say:
                // showing "not paired yet" first would be a lie on every launch.
                (_, false) => const SizedBox.shrink(),
                _ => PairingScreen(
                  reason: _reason,
                  path: _path,
                  onPaired: () => unawaited(_check()),
                ),
              },
            ),
            if (dictating != null && source != null)
              Positioned.fill(
                child: DictateSheet(
                  key: ValueKey('dictate-${dictating.id}'),
                  // Speaking a task: what is said comes back to the card,
                  // which keeps it in the cell that was held. Otherwise it
                  // goes to the agent's terminal.
                  onSaid: _speaking == null
                      ? null
                      : (said) {
                          _speaking?.complete(said);
                          _speaking = null;
                        },
                  heading: _speaking == null ? null : 'say the task',
                  sendLabel: _speaking == null ? 'send' : 'make task',
                  agent:
                      source.snapshot.value.state?.agents
                          .where((x) => x.id == dictating.id)
                          .firstOrNull ??
                      dictating,
                  source: source,
                  onClose: () => setState(() {
                    // Closed without saying anything: whoever asked gets
                    // nothing rather than waiting for ever.
                    _speaking?.complete(null);
                    _speaking = null;
                    _dictating = null;
                  }),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Takes the bundle `agentctl pair --bundle` writes. Pasting is the whole of
/// it: a QR scanner would want a camera permission and a package, and this is
/// a one-off step.
class PairingScreen extends StatefulWidget {
  const PairingScreen({
    super.key,
    this.reason,
    this.path,
    required this.onPaired,
  });

  final String? reason;

  /// Where a pasted bundle is written; null until the directory is known.
  final String? path;
  final VoidCallback onPaired;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text case final t? when t.trim().isNotEmpty) {
      _text.text = t.trim();
      setState(() => _error = null);
    } else {
      setState(() => _error = 'the clipboard has no text');
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final raw = _text.text.trim();
      if (raw.isEmpty) throw const FormatException('paste the bundle first');
      final j = jsonDecode(raw);
      if (j is! Map<String, dynamic>) {
        throw const FormatException('that is not a bundle object');
      }
      AgentsConfig.fromJson(j); // validate before anything is written
      final path = widget.path ?? await configPath();
      final f = File(path);
      await f.parent.create(recursive: true);
      await f.writeAsString(const JsonEncoder.withIndent('  ').convert(j));
      widget.onPaired();
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    } on FileSystemException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('agents deck', style: DeckHud.rm(26, DeckHud.ink, weight: 700)),
        const SizedBox(height: 14),
        Text(
          'This device is not paired yet. On the Mac, run:',
          style: DeckHud.mono(size: 15, color: DeckHud.ink),
        ),
        const SizedBox(height: 10),
        _Code('agentctl pair ipad --scope act --bundle agents.json'),
        const SizedBox(height: 10),
        Text(
          'Paste that file below. It carries this device’s private key, '
          'so delete it on the Mac once this says paired.',
          style: DeckHud.mono(size: 13, color: DeckHud.dim),
        ),
        const SizedBox(height: 18),
        _Field(controller: _text, focus: _focus),
        const SizedBox(height: 14),
        Row(
          children: [
            _Button(label: 'Paste', onTap: _saving ? null : _paste),
            const SizedBox(width: 10),
            _Button(
              label: _saving ? 'checking…' : 'Pair',
              onTap: _saving ? null : _save,
              filled: true,
            ),
          ],
        ),
        if (_error case final e?) ...[
          const SizedBox(height: 14),
          Text(e, style: DeckHud.mono(size: 13, color: DeckHud.accent)),
        ] else if (widget.reason case final r?) ...[
          const SizedBox(height: 14),
          Text(r, style: DeckHud.mono(size: 13, color: DeckHud.dim)),
        ],
      ],
    );
  }
}

class _Code extends StatelessWidget {
  const _Code(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    color: DeckHud.panel,
    child: Text(text, style: DeckHud.rm(13, DeckHud.ink)),
  );
}

class _Field extends StatelessWidget {
  const _Field({required this.controller, required this.focus});

  final TextEditingController controller;
  final FocusNode focus;

  @override
  Widget build(BuildContext context) => Container(
    height: 190,
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: DeckHud.panel,
      border: Border.all(color: DeckHud.dim),
    ),
    child: EditableText(
      controller: controller,
      focusNode: focus,
      style: DeckHud.rm(12, DeckHud.ink),
      cursorColor: DeckHud.accent,
      backgroundCursorColor: DeckHud.dim,
      maxLines: null,
      expands: true,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.multiline,
      selectionColor: DeckHud.accent.withValues(alpha: 0.35),
    ),
  );
}

class _Button extends StatelessWidget {
  const _Button({required this.label, this.onTap, this.filled = false});

  final String label;
  final VoidCallback? onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final off = onTap == null;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        decoration: BoxDecoration(
          color: filled ? DeckHud.ink : null,
          border: Border.all(color: filled ? DeckHud.ink : DeckHud.dim),
        ),
        child: Opacity(
          opacity: off ? 0.5 : 1,
          child: Text(
            label,
            style: DeckHud.mono(
              size: 14,
              color: filled ? DeckHud.bg : DeckHud.ink,
            ),
          ),
        ),
      ),
    );
  }
}
