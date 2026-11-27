// Sessions on another computer.
//
// Some of the work runs on a server rather than on the Mac: Codex sessions on
// a box reached over SSH. The Mac watches them and somebody picks, in
// Settings, which of them belong on the deck. This is the page of those: the
// deck's own grid of tiles, one per chosen session.
//
// Nothing is set up from here. A phone has no terminal to sign in from and no
// business holding an SSH host, so when there is nothing to show the page says
// where to go instead.

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'agents_app.dart' show AgentsEmptyTile;
import 'agents_client.dart';
import 'agents_model.dart';
import 'agents_style.dart';
import 'critter.dart';
import 'critter_look.dart';
import 'theme.dart';
import 'widgets.dart';

/// The grid the sessions are drawn in. A tablet has the width for four
/// across; a phone takes three, since a session's folder has to stay
/// readable and there are rarely many of them anyway.
DeckShape cloudShapeFor(BuildContext context) =>
    MediaQuery.sizeOf(context).shortestSide >= 600
    ? const DeckShape(4, 4)
    : const DeckShape(3, 4);

/// How often the page asks the Mac again. The watcher on the Mac hears from
/// the host every few seconds and keeps the last answer, so asking at this
/// pace costs one local request and no SSH round trip.
const _again = Duration(seconds: 10);

class CloudPage extends StatefulWidget {
  const CloudPage({super.key, required this.source, this.shape});

  final AgentsSource source;

  /// The grid it is drawn in; null takes the shape this screen has room for
  /// ([cloudShapeFor]).
  final DeckShape? shape;

  @override
  State<CloudPage> createState() => _CloudPageState();
}

class _CloudPageState extends State<CloudPage> {
  /// The last answer, kept across a reload so the page never blinks back to
  /// "looking…" while the next one is on its way.
  DeckCloud? _cloud;
  Object? _trouble;
  Timer? _clock;

  /// The session a line is being written to, if any.
  Agent? _writing;

  @override
  void initState() {
    super.initState();
    _ask();
    _clock = Timer.periodic(_again, (_) => _ask());
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _ask() async {
    try {
      final cloud = await widget.source.cloud();
      if (!mounted) return;
      setState(() {
        _cloud = cloud;
        _trouble = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _trouble = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tight = MediaQuery.sizeOf(context).width < 480;
    final shape = widget.shape ?? cloudShapeFor(context);
    final cloud = _cloud;
    final writing = _writing;
    final page = Padding(
      key: const Key('cloud-page'),
      padding: tight
          ? const EdgeInsets.fromLTRB(8, 14, 8, 8)
          : const EdgeInsets.fromLTRB(16, 20, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                'cloud',
                style: DeckHud.rm(22, DeckHud.ink, weight: 700, spacing: -0.3),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _line(cloud),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeckHud.mono(
                    size: 11,
                    color: cloud != null && cloud.configured && !cloud.online
                        ? DeckHud.accent
                        : DeckHud.dim,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(child: _body(shape)),
        ],
      ),
    );
    if (writing == null) return page;
    // The sheet sits over the page rather than on a route of its own: this
    // deck has no navigator, and the page it covers is the context for what
    // is being written.
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        _SendSheet(
          key: ValueKey('cloud-send-${writing.id}'),
          session: writing,
          send: (text) => widget.source.sendCloud(writing.id, text),
          onClose: () => setState(() => _writing = null),
        ),
      ],
    );
  }

  /// What the header says to the right of the page's name: where the sessions
  /// come from, and whether that computer is answering.
  String _line(DeckCloud? cloud) {
    if (cloud == null) return 'asking the deck…';
    if (!cloud.configured) return 'no host yet';
    final where = cloud.host.isEmpty ? 'the host' : cloud.host;
    return switch (cloud.connection) {
      'online' => '$where · connected',
      'connecting' => '$where · connecting',
      _ => '$where · not answering',
    };
  }

  Widget _body(DeckShape shape) {
    final cloud = _cloud;
    if (cloud == null) {
      return Text(
        _trouble == null ? 'looking…' : 'could not ask the deck: $_trouble',
        key: Key(_trouble == null ? 'cloud-looking' : 'cloud-error'),
        style: DeckHud.mono(
          size: 12,
          color: _trouble == null ? DeckHud.dim : DeckHud.accent,
        ),
      );
    }
    // The three ways this page has nothing to draw. Each one is somebody
    // else's doing and is mended in the same place, so each says so.
    if (!cloud.configured) {
      return _Nothing(
        key: const Key('cloud-unset'),
        pose: CritterPose.wait,
        title: 'no computer set up yet',
        lines: const [
          'On the Mac: Settings, then Cloud.',
          'Give it an SSH host and pick the sessions',
          'that belong here.',
        ],
      );
    }
    if (cloud.sessions.isEmpty) {
      return _Nothing(
        key: const Key('cloud-empty'),
        pose: cloud.online ? CritterPose.idle : CritterPose.wait,
        title: cloud.online
            ? 'nothing chosen yet'
            : '${cloud.host} is not answering',
        lines: cloud.online
            ? const [
                'On the Mac: Settings, then Cloud.',
                'Pick the sessions that belong on the deck.',
              ]
            : const [
                'The Mac keeps trying.',
                'Sessions come back when it does.',
              ],
      );
    }
    final room = shape.cells;
    final sessions = cloud.sessions;
    return DeckGrid(
      key: const Key('cloud-grid'),
      square: false,
      columns: shape.columns,
      rows: shape.rows,
      cells: [
        for (var i = 0; i < room; i++)
          if (i < sessions.length)
            _CloudTile(
              key: Key('cloud-$i'),
              session: sessions[i],
              small: shape.columns >= 4,
              dim: !cloud.online,
              onTap: () => setState(() => _writing = sessions[i]),
            )
          else
            const AgentsEmptyTile(key: Key('cloud-empty-cell')),
      ],
    );
  }
}

/// A session's tile: whose folder it is, what it is called and what it is
/// doing, drawn as the deck draws its own agents.
class _CloudTile extends StatelessWidget {
  const _CloudTile({
    super.key,
    required this.session,
    required this.onTap,
    this.small = false,
    this.dim = false,
  });

  final Agent session;

  /// Drawn for a four-across grid: the same tile with less in it.
  final bool small;

  /// The host is not answering, so what is drawn is the last that was heard.
  final bool dim;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (context, pressed) {
      final ink = pressed ? DeckHud.bg : DeckHud.ink;
      return Container(
        color: pressed ? DeckHud.ink : DeckHud.panel,
        padding: const EdgeInsets.all(4),
        child: LayoutBuilder(
          builder: (context, box) {
            final scale = (box.maxWidth / 120).clamp(0.5, 1.0);
            final meta = (small ? 8.0 : 10.5) * scale;
            final label = (small ? 9.0 : 11.5) * scale;
            final mascot = (small ? 54.0 : 64.0) * scale;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // What it is doing on the left, when it last did anything
                // on the right, hard against the tile's own edges.
                Row(
                  children: [
                    Text(
                      _doing(session),
                      maxLines: 1,
                      style: DeckHud.mono(
                        size: meta,
                        color: pressed
                            ? DeckHud.bg
                            : (_wants(session) ? DeckHud.accent : DeckHud.dim),
                      ),
                    ),
                    const Spacer(),
                    if (session.lastActive case final at?)
                      Text(
                        _ago(at, DateTime.now()),
                        maxLines: 1,
                        style: DeckHud.mono(
                          size: meta,
                          color: pressed ? DeckHud.bg : DeckHud.dim,
                        ),
                      ),
                  ],
                ),
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: agentMascot(
                        session,
                        pose: dim ? CritterPose.wait : CritterPose.idle,
                        width: mascot,
                        centerBody: true,
                        showBubble: false,
                        body: pressed
                            ? DeckHud.bg
                            : (dim ? DeckHud.dim : DeckHud.ink),
                        cut: pressed ? DeckHud.ink : DeckHud.panel,
                      ),
                    ),
                  ),
                ),
                Text(
                  session.title.isEmpty ? session.id : session.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: DeckHud.mono(size: label, color: ink),
                ),
                if (session.folder.isNotEmpty &&
                    session.folder != session.title)
                  Text(
                    session.folder,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DeckHud.mono(
                      size: meta,
                      color: pressed ? DeckHud.bg : DeckHud.dim,
                    ),
                  ),
              ],
            );
          },
        ),
      );
    },
  );
}

/// The page with nothing in it: a critter, a line saying why, and where to
/// mend it.
class _Nothing extends StatelessWidget {
  const _Nothing({
    super.key,
    required this.pose,
    required this.title,
    this.lines = const [],
  });

  final CritterPose pose;
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CritterSprite(
          pose: pose,
          width: 72,
          body: DeckHud.dim,
          cut: DeckHud.bg,
        ),
        const SizedBox(height: 14),
        Text(
          title,
          textAlign: TextAlign.center,
          style: DeckHud.rm(16, DeckHud.ink, weight: 700),
        ),
        const SizedBox(height: 8),
        for (final line in lines)
          Text(
            line,
            textAlign: TextAlign.center,
            style: DeckHud.mono(size: 11, color: DeckHud.dim),
          ),
      ],
    ),
  );
}

/// Writing a line to a session on the other computer. It goes on that
/// session's queue rather than into a terminal: nothing here is typing at a
/// screen somebody is watching, and Codex takes it when its turn ends.
class _SendSheet extends StatefulWidget {
  const _SendSheet({
    super.key,
    required this.session,
    required this.send,
    required this.onClose,
  });

  final Agent session;
  final Future<AgentsResult> Function(String text) send;
  final VoidCallback onClose;

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _sending = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    _focus.requestFocus();
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _note = null;
    });
    final r = await widget.send(text);
    if (!mounted) return;
    if (r.isOk) {
      widget.onClose();
      return;
    }
    setState(() {
      _sending = false;
      _note = r.message ?? 'it did not go';
    });
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return ColoredBox(
      key: const Key('cloud-send'),
      color: DeckHud.bg,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              session.title.isEmpty ? session.id : session.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: DeckHud.rm(20, DeckHud.ink, weight: 700),
            ),
            const SizedBox(height: 4),
            Text(
              session.folder.isEmpty
                  ? 'on the other computer'
                  : '${session.folder} · on the other computer',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DeckHud.mono(size: 11, color: DeckHud.dim),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: DeckHud.panel,
                border: Border.all(color: DeckHud.dim, width: 1),
              ),
              child: EditableText(
                key: const Key('cloud-send-text'),
                controller: _text,
                focusNode: _focus,
                style: DeckHud.mono(size: 14, color: DeckHud.ink),
                cursorColor: DeckHud.accent,
                backgroundCursorColor: DeckHud.dim,
                maxLines: 3,
                minLines: 3,
                autocorrect: false,
                enableSuggestions: false,
                selectionColor: DeckHud.accent.withValues(alpha: 0.35),
                onSubmitted: (_) => _send(),
              ),
            ),
            if (_note case final note?) ...[
              const SizedBox(height: 8),
              Text(
                note,
                key: const Key('cloud-send-note'),
                maxLines: 3,
                style: DeckHud.mono(size: 11, color: DeckHud.accent),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: AgentButton(
                    key: const Key('cloud-send-cancel'),
                    label: 'back',
                    onTap: _sending ? null : widget.onClose,
                    height: 52,
                    fontSize: 16,
                    fill: DeckHud.panel,
                    ink: DeckHud.ink,
                    outline: DeckHud.dim,
                    pressedFill: DeckHud.ink,
                    pressedInk: DeckHud.bg,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AgentButton(
                    key: const Key('cloud-send-go'),
                    label: _sending ? 'sending…' : 'queue it',
                    onTap: _sending ? null : _send,
                    height: 52,
                    fontSize: 16,
                    fill: _sending ? DeckHud.panel : DeckHud.accent,
                    ink: _sending ? DeckHud.dim : DeckHud.bg,
                    outline: _sending ? DeckHud.panel : DeckHud.accent,
                    pressedFill: DeckHud.ink,
                    pressedInk: DeckHud.bg,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'it waits on the session\'s queue and goes in when its turn ends.',
              style: DeckHud.mono(size: 11, color: DeckHud.dim),
            ),
            const Spacer(),
          ],
        ),
      ),
    );
  }
}

/// How long ago it last did anything, in the deck's own short way.
String _ago(DateTime at, DateTime now) {
  final d = now.difference(at.toLocal());
  if (d.inMinutes < 1) return 'now';
  if (d.inHours < 1) return '${d.inMinutes}m';
  if (d.inHours < 48) return '${d.inHours}h';
  return '${d.inDays}d';
}

/// What a session is doing, in a word. The deck's own tiles say more than
/// this, but they have the agent's whole state to say it from; a session on
/// another computer is known by what its transcript last showed.
String _doing(Agent a) => switch (a.status) {
  AgentStatus.running => 'working',
  AgentStatus.waiting => 'needs you',
  AgentStatus.starting => 'starting',
  AgentStatus.error => 'error',
  AgentStatus.exited => 'ended',
  AgentStatus.idle => 'idle',
  AgentStatus.unknown => 'session',
};

/// Whether it is asking for somebody, which is the one thing on this page
/// worth drawing in the accent.
bool _wants(Agent a) =>
    a.status == AgentStatus.waiting || a.status == AgentStatus.error;
