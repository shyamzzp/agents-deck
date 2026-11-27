import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'agents_config.dart';
import 'agents_model.dart';
import 'deck_layout.dart';

/// Where the link to the agents daemon stands.
enum AgentsLink {
  /// No pairing values on this panel yet.
  unconfigured,

  /// First connect in flight (nothing received yet).
  connecting,

  /// Event stream up; [AgentsSnapshot.state] is live.
  connected,

  /// The stream dropped and is being picked up again, quietly. A reconnect
  /// takes a second or two and says nothing about the fleet, so the deck
  /// keeps drawing the last state as though nothing happened. Becomes
  /// [offline] when the outage outlasts [HttpAgentsClient.offlineAfter].
  reconnecting,

  /// Lost or refused for long enough to be worth saying. The last state (if
  /// any) is kept so the grid can show it dimmed.
  offline,
}

/// What the UI renders from: the link, the latest fleet state, and a short
/// reason when something is wrong ("certificate mismatch", "not paired",
/// "connection refused").
@immutable
class AgentsSnapshot {
  const AgentsSnapshot({required this.link, this.state, this.problem});

  final AgentsLink link;
  final AgentsState? state;
  final String? problem;

  AgentsSnapshot copyWith({
    AgentsLink? link,
    AgentsState? state,
    String? problem,
  }) => AgentsSnapshot(
    link: link ?? this.link,
    state: state ?? this.state,
    problem: problem,
  );
}

enum AgentsResultKind {
  ok,

  /// 409: the prompt was answered/replaced meanwhile.
  conflict,

  /// 400: the key isn't one of the prompt's options.
  rejected,

  /// Network, auth, timeout or server error.
  failed,
}

@immutable
class AgentsResult {
  const AgentsResult(this.kind, [this.message]);

  static const ok = AgentsResult(AgentsResultKind.ok);

  final AgentsResultKind kind;
  final String? message;

  bool get isOk => kind == AgentsResultKind.ok;

  @override
  String toString() => 'AgentsResult($kind, $message)';
}

/// The agents app's only dependency: a live fleet state plus the three
/// commands the daemon accepts. [HttpAgentsClient] talks to `agentctl serve`;
/// `FakeAgentsSource` serves the protocol fixture (tests, demo mode).
abstract class AgentsSource {
  ValueListenable<AgentsSnapshot> get snapshot;

  /// `POST /v1/agents/{id}/answer {"promptId", "key"}`.
  Future<AgentsResult> answer(String agentId, String promptId, String key);

  /// `POST /v1/agents/{id}/focus` — brings its terminal to the front.
  Future<AgentsResult> focus(String agentId);

  /// `POST /v1/agents/{id}/interrupt` — Esc (stops the current turn).
  Future<AgentsResult> interrupt(String agentId);

  /// `POST /v1/agents/{id}/dismiss` — stops the agent if still alive and
  /// removes it from the fleet.
  Future<AgentsResult> dismiss(String agentId);

  /// `POST /v1/agents/{id}/resume` — restarts an exited Claude agent on its
  /// previous conversation.
  Future<AgentsResult> resume(String agentId);

  /// `POST /v1/agents/{id}/pet/hatch`: hatches the agent's pet egg that is
  /// ready ([AgentPet.ready]); a conflict when it isn't (or has hatched, or
  /// Agent pets is off).
  Future<AgentsResult> hatch(String agentId);

  /// `POST /v1/agents/{id}/move` — puts the agent at board position [slot]
  /// (free or not; an agent already there swaps into the old position).
  Future<AgentsResult> move(String agentId, int slot);

  /// `POST /v1/agents/{id}/prompt` — sends the agent something to do. It
  /// goes on its queue by default, so asking while it works does not cut the
  /// turn short.
  /// [taskId] says the text is one of the agent's own tasks, so the service
  /// can follow what becomes of it and the card can draw the tile working.
  Future<AgentsResult> prompt(
    String agentId,
    String text, {
    String mode,
    String? taskId,
  });

  /// `GET /v1/agents/{id}/prompts` — every prompt of the session, newest
  /// first, as the card lists them behind its turn count.
  Future<List<AgentPrompted>> prompts(String agentId);

  /// `GET /v1/layout?short=<the screen's shortest side in points>` — the
  /// deck this device draws, which is kept on the Mac under its pairing
  /// name. Null when the deck cannot be reached or has nothing to say, so
  /// the caller keeps what it had.
  Future<DeckLayout?> layout(int shortestSide);

  /// `POST /v1/layout` — hands this screen's own deck to the Mac, which
  /// takes it only while it holds none for this device. The one time a
  /// screen writes a layout: afterwards it is set up on the Mac.
  Future<AgentsResult> seedLayout(DeckLayout layout, String form);

  /// `GET /v1/cloud` — the Codex sessions on another computer that were
  /// chosen for this deck, with the host and whether it is answering.
  Future<DeckCloud> cloud();

  /// `POST /v1/cloud/{id}/prompt {"text"}` — puts a line on a chosen remote
  /// session's queue. Only a session chosen on the Mac can be sent to.
  Future<AgentsResult> sendCloud(String sessionId, String text);

  /// `GET /v1/artifacts` — what the agents made that a browser can open,
  /// newest first.
  Future<List<AgentArtifact>> artifacts();

  /// `POST /v1/artifacts/open {"path"}` — opens one in the browser on the
  /// computer the deck runs on. Only a file an agent wrote can be opened.
  Future<AgentsResult> openArtifact(String path);

  /// `POST /v1/agents/{id}/tasks {"text", "name", "slot"}` — keeps a prompt as
  /// one of the agent's own tasks, which the quick list draws beside the
  /// built-in ones. An empty name is taken from the text, in the service's own
  /// short way; [slot] is the cell of the board it was made in.
  Future<AgentsResult> addTask(
    String agentId,
    String text, {
    String name,
    int slot,
  });

  /// `POST /v1/agents/{id}/tasks/{taskId}/remove` — takes one away again.
  Future<AgentsResult> removeTask(String agentId, String taskId);

  /// `POST /v1/agents/{id}/tasks/{taskId}/move {"to"}` — puts a task at that
  /// rank within its own band: the ones a person made hold the front of the
  /// list, the mined ones follow, and neither moves into the other's places.
  Future<AgentsResult> moveTask(String agentId, String taskId, int to);

  /// `POST /v1/agents/{id}/tasks/{taskId}/pin {"pinned"}` — keeps a task
  /// through every rotation, or lets it rotate again.
  Future<AgentsResult> pinTask(String agentId, String taskId, bool pinned);

  /// `POST /v1/agents/{id}/tasks/{name}/edit {"name", "text"}` — renames a
  /// task and rewrites what it says. A task is addressed by its name rather
  /// than by an id: the name is what the screen shows and what a person
  /// types, and a built-in task has no id to address it by. Saving a
  /// built-in one keeps it as a task of the agent's own.
  Future<AgentsResult> editTask(
    String agentId,
    String name, {
    required String newName,
    required String text,
  });

  /// `POST /v1/agents/{id}/tasks-order {"names"}` — the order a drag left
  /// the quick list in, by name. The built-in eight and the agent's own are
  /// one line of tiles on the screen, so they are dragged past each other
  /// rather than each within its own band.
  Future<AgentsResult> orderTasks(String agentId, List<String> names);

  /// `GET /v1/live` — Claude sessions started by hand in other terminals.
  Future<List<LiveSession>> liveSessions();

  /// `POST /v1/live/{session}/add` — puts one on the deck, at [slot] if given.
  Future<AgentsResult> addLive(String sessionId, {int? slot});

  /// `POST /v1/agents/{id}/hat` — picks the hat of the agent's working
  /// folder ([shape] + optional [color]), or back to the automatic one.
  /// [critter] picks the creature that folder wears in place of the deck's
  /// own ([critterLooks], or "" for the critter); left out, it keeps the one
  /// it wears.
  Future<AgentsResult> setHat(
    String agentId, {
    String? shape,
    String? color,
    String? critter,
    bool auto = false,
  });

  /// `GET /v1/accounts` — the Claude accounts set up on the Mac (empty while
  /// there is only one).
  Future<List<AgentAccount>> accounts();

  /// `POST /v1/agents/{id}/handoff {"account"}` — continues the agent's
  /// conversation in another Claude account. A deck agent stops and comes
  /// back in the same tile; a watched session gets a new agent and keeps
  /// running in its terminal. On success [AgentsResult.message] is the id of
  /// the agent now running the conversation.
  Future<AgentsResult> handoff(String agentId, String account);

  /// One-off `GET /v1/state` (after a 409, so the new prompt shows at once).
  Future<void> refresh();

  /// `POST /v1/magic/view {"ids"}`: as the magic trick's giver, the agents
  /// this screen shows now, in order (what the next take takes).
  Future<AgentsResult> magicView(List<String> ids);

  void dispose();
}

// ---- Server-Sent Events ------------------------------------------------------

@immutable
class SseEvent {
  const SseEvent(this.event, this.data, {this.id});

  /// Event type (`message` when the frame had no `event:` field).
  final String event;
  final String data;
  final String? id;
}

/// Incremental `text/event-stream` parser (WHATWG rules): feed decoded
/// chunks as they arrive — split anywhere, even inside a CRLF — and get
/// back the events they complete. Comment lines (`: ping`) are dropped,
/// multi-line `data:` fields join with `\n`, a frame without data is not
/// dispatched.
class SseParser {
  final _line = StringBuffer();
  final _data = StringBuffer();
  bool _hasData = false;
  String _event = '';
  String? _id;
  bool _skipLf = false;

  List<SseEvent> add(String chunk) {
    final out = <SseEvent>[];
    for (var i = 0; i < chunk.length; i++) {
      final c = chunk.codeUnitAt(i);
      if (_skipLf) {
        _skipLf = false;
        if (c == 0x0A) continue; // second half of a CRLF split across chunks
      }
      if (c == 0x0D || c == 0x0A) {
        _skipLf = c == 0x0D;
        final ev = _endLine(_line.toString());
        _line.clear();
        if (ev != null) out.add(ev);
      } else {
        _line.writeCharCode(c);
      }
    }
    return out;
  }

  SseEvent? _endLine(String line) {
    if (line.isEmpty) return _dispatch();
    if (line.startsWith(':')) return null; // comment / keep-alive
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        _event = value;
      case 'data':
        if (_hasData) _data.write('\n');
        _data.write(value);
        _hasData = true;
      case 'id':
        if (!value.contains('\u0000')) _id = value;
      default:
        break; // retry / unknown fields: ignored
    }
    return null;
  }

  SseEvent? _dispatch() {
    final ev = _hasData
        ? SseEvent(
            _event.isEmpty ? 'message' : _event,
            _data.toString(),
            id: _id,
          )
        : null;
    _data.clear();
    _hasData = false;
    _event = '';
    return ev;
  }
}

/// Reconnect delays: 1 s, 2 s, 4 s, 8 s, then 10 s flat; [reset] after a
/// connection actually delivered state.
class Backoff {
  Backoff({
    this.initial = const Duration(seconds: 1),
    this.max = const Duration(seconds: 10),
  });

  final Duration initial;
  final Duration max;
  int _attempt = 0;

  Duration next() {
    final ms = initial.inMilliseconds * (1 << _attempt.clamp(0, 20));
    if (ms < max.inMilliseconds) _attempt++;
    return Duration(
      milliseconds: ms < max.inMilliseconds ? ms : max.inMilliseconds,
    );
  }

  void reset() => _attempt = 0;
}

// ---- real client -----------------------------------------------------------------

class _Problem implements Exception {
  const _Problem(this.message);
  final String message;
}

/// Live link to `agentctl serve` over HTTPS on the LAN.
///
/// * Server identity: the daemon's self-signed certificate is accepted iff
///   the SHA-256 of its DER bytes equals the paired fingerprint. The client
///   trusts NO certificate authorities (so every certificate reaches the pin
///   check — a CA-valid one included) and verification is never disabled.
/// * `GET /v1/events` (SSE) with the bearer token; every `state` event
///   replaces the snapshot. More than 40 s without a byte (the daemon pings
///   every 15 s) counts as a dead link.
/// * Reconnects with [Backoff] 1 s → 10 s. The pairing file is re-read on
///   every attempt, so values saved from the setup page apply without a
///   restart.
class HttpAgentsClient implements AgentsSource {
  HttpAgentsClient({
    (AgentsConfig?, String?) Function()? loadConfig,
    this.silenceTimeout = const Duration(seconds: 40),
    this.requestTimeout = const Duration(seconds: 5),
    this.handoffTimeout = const Duration(seconds: 20),
    this.unconfiguredPoll = const Duration(seconds: 5),
    this.offlineAfter = const Duration(seconds: 20),
    Backoff? backoff,
  }) : _loadConfig = loadConfig ?? AgentsConfig.load,
       _backoff = backoff ?? Backoff() {
    unawaited(_run());
  }

  final (AgentsConfig?, String?) Function() _loadConfig;
  final Duration silenceTimeout;
  final Duration requestTimeout;

  /// Handoff stops the agent and waits for it to exit before answering.
  final Duration handoffTimeout;
  final Duration unconfiguredPoll;

  /// How long the link may be down before the deck says so. Under this, a
  /// drop is a reconnect the UI stays quiet about; over it, the deck dims
  /// and the chip appears.
  final Duration offlineAfter;
  final Backoff _backoff;

  final _snapshot = ValueNotifier(
    const AgentsSnapshot(link: AgentsLink.connecting),
  );

  @override
  ValueListenable<AgentsSnapshot> get snapshot => _snapshot;

  bool _closed = false;
  AgentsConfig? _config;
  String? _configKey;
  HttpClient? _client;

  /// Set by the certificate callback when the server presented a
  /// certificate whose fingerprint isn't the paired one.
  bool _pinMismatch = false;

  /// This attempt failed for a reason retrying cannot mend: the wrong
  /// certificate, or a device the daemon doesn't know. Said at once rather
  /// than after the grace period, since waiting only hides it.
  bool _fatal = false;

  StreamSubscription<String>? _sub;
  Completer<void>? _streamDone;
  Timer? _sleepTimer;
  Completer<void>? _sleeping;

  /// When the link went down, cleared by the next state that arrives. The
  /// deck is told only once the outage reaches [offlineAfter], which this
  /// timer waits out: the retry loop may be asleep for up to 10 s, and an
  /// outage should be announced on time rather than at the next attempt.
  DateTime? _downSince;
  Timer? _offlineTimer;

  void _set(AgentsSnapshot s) {
    if (!_closed) _snapshot.value = s;
  }

  Future<void> _sleep(Duration d) {
    final c = _sleeping = Completer<void>();
    _sleepTimer = Timer(d, () {
      if (!c.isCompleted) c.complete();
    });
    return c.future;
  }

  HttpClient _clientFor(AgentsConfig cfg) {
    final key = jsonEncode(cfg.toJson());
    if (_client != null && key == _configKey) return _client!;
    _client?.close(force: true);
    _configKey = key;
    final HttpClient client;
    if (cfg.socketPath case final path?) {
      // The daemon on this Mac: its unix socket, no TLS and no network.
      client = HttpClient()
        ..connectionFactory = (uri, proxyHost, proxyPort) =>
            Socket.startConnect(
              InternetAddress(path, type: InternetAddressType.unix),
              0,
            );
    } else {
      // TLS with this device's certificate; the server must chain to the
      // deck's CA. A host name the certificate doesn't cover lands in the
      // callback, which accepts exactly the paired listener certificate.
      final ctx = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificatesBytes(utf8.encode(cfg.ca))
        ..useCertificateChainBytes(utf8.encode(cfg.cert))
        ..usePrivateKeyBytes(utf8.encode(cfg.key));
      client = HttpClient(context: ctx)
        ..badCertificateCallback = (cert, host, port) {
          final fp = cfg.fingerprint;
          final ok = fp != null && fingerprintMatches(cert.der, fp);
          if (!ok) _pinMismatch = true;
          return ok;
        };
    }
    client
      ..connectionTimeout = requestTimeout
      ..idleTimeout = const Duration(seconds: 30);
    return _client = client;
  }

  Future<void> _run() async {
    while (!_closed) {
      final (cfg, reason) = _loadConfig();
      _config = cfg;
      if (cfg == null) {
        _client?.close(force: true);
        _client = null;
        _configKey = null;
        _set(AgentsSnapshot(link: AgentsLink.unconfigured, problem: reason));
        await _sleep(unconfiguredPoll);
        continue;
      }
      if (_snapshot.value.link == AgentsLink.unconfigured) {
        _set(const AgentsSnapshot(link: AgentsLink.connecting));
      }
      String problem;
      try {
        await _stream(cfg);
        problem = 'connection closed';
      } catch (e) {
        problem = _describe(e);
      }
      if (_closed) break;
      _down(problem);
      await _sleep(_backoff.next());
    }
  }

  /// The stream dropped or was refused. The last fleet stays on screen
  /// either way; what changes is whether the deck is told. A reconnect
  /// lands within a second or two, so for the first [offlineAfter] the link
  /// is [AgentsLink.reconnecting] and the UI says nothing. A problem that
  /// retrying cannot mend (the wrong certificate, an unpaired device) is
  /// worth saying at once, so it skips the wait.
  void _down(String problem) {
    final now = DateTime.now();
    final since = _downSince ??= now;
    final left = offlineAfter - now.difference(since);
    _offlineTimer?.cancel();
    _offlineTimer = null;
    if (_fatal || _pinMismatch || left <= Duration.zero) {
      _set(_downSnapshot(AgentsLink.offline, problem));
      return;
    }
    _set(_downSnapshot(AgentsLink.reconnecting, problem));
    _offlineTimer = Timer(left, () {
      if (_closed || _downSince == null) return;
      _set(_downSnapshot(AgentsLink.offline, _snapshot.value.problem));
    });
  }

  AgentsSnapshot _downSnapshot(AgentsLink link, String? problem) =>
      AgentsSnapshot(
        link: link,
        state: _snapshot.value.state,
        problem: problem,
      );

  /// Wakes the link up now rather than at the next retry. A phone that has
  /// been in a pocket comes back to a socket the system suspended and the
  /// far end has already given up on: nothing arrives on it, and without
  /// this the screen waits out the silence watchdog before trying again.
  void nudge() {
    if (_closed) return;
    _backoff.reset();
    _sleepTimer?.cancel();
    if (_sleeping case final c? when !c.isCompleted) c.complete();
    if (_streamDone case final d? when !d.isCompleted) d.complete();
  }

  /// State arrived: the link is whole again, and the next drop starts its
  /// own grace period rather than inheriting this one.
  void _up(AgentsState state) {
    _downSince = null;
    _offlineTimer?.cancel();
    _offlineTimer = null;
    _backoff.reset();
    _set(AgentsSnapshot(link: AgentsLink.connected, state: state));
  }

  Future<void> _stream(AgentsConfig cfg) async {
    _pinMismatch = false;
    _fatal = false;
    final client = _clientFor(cfg);
    final req = await client
        .getUrl(cfg.endpoint(const ['v1', 'events']))
        .timeout(requestTimeout);
    req.headers
      ..set(HttpHeaders.acceptHeader, 'text/event-stream')
      ..set(HttpHeaders.cacheControlHeader, 'no-cache');
    final res = await req.close().timeout(requestTimeout);
    if (res.statusCode != 200) {
      final body = await _readBody(res);
      _fatal = res.statusCode == 401 || res.statusCode == 403;
      throw _Problem(_httpProblem(res.statusCode, body));
    }
    final parser = SseParser();
    final done = _streamDone = Completer<void>();
    Timer? watchdog;
    void arm() {
      watchdog?.cancel();
      watchdog = Timer(silenceTimeout, () {
        if (!done.isCompleted) {
          done.completeError(const _Problem('stream went silent'));
        }
      });
    }

    arm();
    _sub = res
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          (chunk) {
            arm();
            for (final ev in parser.add(chunk)) {
              if (ev.event != 'state') continue;
              try {
                _up(AgentsState.fromJson(jsonDecode(ev.data)));
              } catch (_) {
                // A malformed frame is skipped; the next one replaces it anyway.
              }
            }
          },
          onError: (Object e) {
            if (!done.isCompleted) done.completeError(e);
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
    try {
      await done.future;
    } finally {
      watchdog?.cancel();
      await _sub?.cancel();
      _sub = null;
    }
  }

  Future<String> _readBody(HttpClientResponse res) async {
    try {
      return await res
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(requestTimeout);
    } catch (_) {
      return '';
    }
  }

  static String? _errorField(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] is String) return j['error'] as String;
    } catch (_) {}
    return null;
  }

  static String? _idField(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['id'] is String) return j['id'] as String;
    } catch (_) {}
    return null;
  }

  static String _httpProblem(int code, String body) {
    if (code == 401) return 'not paired: run agentctl pair on the mac';
    if (code == 403) return _errorField(body) ?? 'not allowed for this device';
    return _errorField(body) ?? 'http $code';
  }

  String _describe(Object e) {
    if (e is _Problem) return e.message;
    if (_pinMismatch) return 'certificate mismatch';
    if (e is TimeoutException) return 'timed out';
    if (e is HandshakeException || e is TlsException) {
      return 'tls handshake failed: revoked, or paired with another mac?';
    }
    if (e is SocketException) {
      final m = e.osError?.message ?? e.message;
      return m.isEmpty ? 'unreachable' : m.toLowerCase();
    }
    if (e is HttpException) return e.message;
    return '$e';
  }

  Future<AgentsResult> _post(
    String agentId,
    String verb, [
    Map<String, dynamic>? body,
  ]) => _postPath(['v1', 'agents', agentId, verb], body);

  Future<AgentsResult> _postPath(
    List<String> path, [
    Map<String, dynamic>? body,
    bool returnId = false,
    Duration? timeout,
  ]) async {
    final cfg = _config;
    if (cfg == null) {
      return const AgentsResult(AgentsResultKind.failed, 'not paired');
    }
    try {
      final req = await _clientFor(
        cfg,
      ).postUrl(cfg.endpoint(path)).timeout(requestTimeout);
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        req.headers.contentType = ContentType.json;
        req.contentLength = bytes.length;
        req.add(bytes);
      } else {
        req.contentLength = 0;
      }
      final res = await req.close().timeout(timeout ?? requestTimeout);
      final text = await _readBody(res);
      final code = res.statusCode;
      if (code >= 200 && code < 300) {
        if (!returnId) return AgentsResult.ok;
        return AgentsResult(AgentsResultKind.ok, _idField(text));
      }
      if (code == 409) {
        return AgentsResult(
          AgentsResultKind.conflict,
          _errorField(text) ?? 'prompt changed',
        );
      }
      if (code == 400) {
        return AgentsResult(
          AgentsResultKind.rejected,
          _errorField(text) ?? 'not an option',
        );
      }
      return AgentsResult(AgentsResultKind.failed, _httpProblem(code, text));
    } catch (e) {
      return AgentsResult(AgentsResultKind.failed, _describe(e));
    }
  }

  @override
  Future<AgentsResult> answer(String agentId, String promptId, String key) =>
      _post(agentId, 'answer', {'promptId': promptId, 'key': key});

  @override
  Future<AgentsResult> focus(String agentId) => _post(agentId, 'focus');

  @override
  Future<AgentsResult> interrupt(String agentId) => _post(agentId, 'interrupt');

  @override
  Future<AgentsResult> dismiss(String agentId) => _post(agentId, 'dismiss');

  @override
  Future<AgentsResult> resume(String agentId) => _post(agentId, 'resume');

  @override
  Future<AgentsResult> hatch(String agentId) =>
      _postPath(['v1', 'agents', agentId, 'pet', 'hatch']);

  @override
  Future<AgentsResult> move(String agentId, int slot) =>
      _postPath(['v1', 'agents', agentId, 'move'], {'slot': slot});

  @override
  Future<AgentsResult> prompt(
    String agentId,
    String text, {
    String mode = 'queue',
    String? taskId,
  }) =>
      _post(agentId, 'prompt', {'text': text, 'mode': mode, 'taskId': ?taskId});

  @override
  Future<AgentsResult> magicView(List<String> ids) =>
      _postPath(['v1', 'magic', 'view'], {'ids': ids});

  /// `GET` [path] and the list under [field] of its JSON object; empty on
  /// any failure.
  /// One JSON object from the API, or null when it cannot be had. An empty
  /// answer reads as "nothing yet" rather than an error: the pages that use
  /// it have something to say either way.
  Future<Map<String, dynamic>?> _getMap(
    List<String> path, [
    Map<String, String>? query,
  ]) async {
    final cfg = _config;
    if (cfg == null) return null;
    try {
      var url = cfg.endpoint(path);
      if (query != null) url = url.replace(queryParameters: query);
      final req = await _clientFor(
        cfg,
      ).getUrl(url).timeout(requestTimeout);
      final res = await req.close().timeout(requestTimeout);
      final text = await _readBody(res);
      if (res.statusCode != 200) return null;
      final j = jsonDecode(text);
      return j is Map<String, dynamic> ? j : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> _getList(
    List<String> path,
    String field,
  ) async {
    final cfg = _config;
    if (cfg == null) return const [];
    try {
      final req = await _clientFor(
        cfg,
      ).getUrl(cfg.endpoint(path)).timeout(requestTimeout);
      final res = await req.close().timeout(requestTimeout);
      final text = await _readBody(res);
      if (res.statusCode != 200) return const [];
      final j = jsonDecode(text);
      final list = j is Map<String, dynamic> ? j[field] : null;
      return [
        if (list is List)
          for (final x in list)
            if (x is Map<String, dynamic>) x,
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<AgentPrompted>> prompts(String agentId) async => [
    for (final x in await _getList([
      'v1',
      'agents',
      agentId,
      'prompts',
    ], 'prompts'))
      AgentPrompted.fromJson(x),
  ];

  @override
  Future<List<AgentArtifact>> artifacts() async => [
    for (final x in await _getList(['v1', 'artifacts'], 'artifacts'))
      ?AgentArtifact.fromJson(x),
  ];

  @override
  Future<AgentsResult> openArtifact(String path) =>
      _postPath(['v1', 'artifacts', 'open'], {'path': path});

  @override
  Future<DeckLayout?> layout(int shortestSide) async {
    final json = await _getMap(['v1', 'layout'], {'short': '$shortestSide'});
    // An older service has no layouts and answers {}: the screen keeps what
    // it cached rather than jumping to a default deck.
    if (json == null || json.isEmpty) return null;
    return DeckLayout.fromJson(json);
  }

  @override
  Future<AgentsResult> seedLayout(DeckLayout layout, String form) =>
      _postPath(['v1', 'layout'], {...layout.toJson(), 'form': form});

  @override
  Future<DeckCloud> cloud() async =>
      DeckCloud.fromJson(await _getMap(['v1', 'cloud']));

  // A queue travels over SSH to another computer and back, which takes longer
  // than anything else the deck sends, so it waits as a handoff does.
  @override
  Future<AgentsResult> sendCloud(String sessionId, String text) => _postPath([
    'v1',
    'cloud',
    sessionId,
    'prompt',
  ], {'text': text}, false, handoffTimeout);

  @override
  Future<AgentsResult> addTask(
    String agentId,
    String text, {
    String name = '',
    int slot = 0,
  }) => _postPath(
    ['v1', 'agents', agentId, 'tasks'],
    {
      'text': text,
      if (name.isNotEmpty) 'name': name,
      if (slot > 0) 'slot': slot,
    },
    false,
    const Duration(seconds: 10),
  );

  @override
  Future<AgentsResult> moveTask(String agentId, String taskId, int to) =>
      _postPath(
        ['v1', 'agents', agentId, 'tasks', taskId, 'move'],
        {'to': to},
        false,
        const Duration(seconds: 10),
      );

  @override
  Future<AgentsResult> pinTask(String agentId, String taskId, bool pinned) =>
      _postPath(
        ['v1', 'agents', agentId, 'tasks', taskId, 'pin'],
        {'pinned': pinned},
        false,
        const Duration(seconds: 10),
      );

  @override
  Future<AgentsResult> editTask(
    String agentId,
    String name, {
    required String newName,
    required String text,
  }) => _postPath(
    ['v1', 'agents', agentId, 'tasks', name, 'edit'],
    {'name': newName, 'text': text},
    false,
    const Duration(seconds: 10),
  );

  @override
  Future<AgentsResult> orderTasks(String agentId, List<String> names) =>
      _postPath(
        ['v1', 'agents', agentId, 'tasks-order'],
        {'names': names},
        false,
        const Duration(seconds: 10),
      );

  @override
  Future<AgentsResult> removeTask(String agentId, String taskId) => _postPath(
    ['v1', 'agents', agentId, 'tasks', taskId, 'remove'],
    const <String, Object?>{},
    false,
    const Duration(seconds: 10),
  );

  @override
  Future<List<LiveSession>> liveSessions() async => [
    for (final x in await _getList(const ['v1', 'live'], 'sessions'))
      LiveSession.fromJson(x),
  ];

  @override
  Future<List<AgentAccount>> accounts() async => [
    for (final x in await _getList(const ['v1', 'accounts'], 'accounts'))
      ?AgentAccount.fromJson(x),
  ];

  @override
  Future<AgentsResult> handoff(String agentId, String account) => _postPath(
    ['v1', 'agents', agentId, 'handoff'],
    {'account': account},
    true,
    handoffTimeout, // the deck waits for the agent to stop first
  );

  @override
  Future<AgentsResult> setHat(
    String agentId, {
    String? shape,
    String? color,
    String? critter,
    bool auto = false,
  }) => _postPath(
    ['v1', 'agents', agentId, 'hat'],
    auto
        ? {'auto': true}
        : {'shape': shape, 'color': ?color, 'critter': ?critter},
  );

  @override
  Future<AgentsResult> addLive(String sessionId, {int? slot}) => _postPath([
    'v1',
    'live',
    sessionId,
    'add',
  ], slot == null ? null : {'slot': slot});

  @override
  Future<void> refresh() async {
    final cfg = _config;
    if (cfg == null) return;
    try {
      final req = await _clientFor(
        cfg,
      ).getUrl(cfg.endpoint(const ['v1', 'state'])).timeout(requestTimeout);
      final res = await req.close().timeout(requestTimeout);
      final text = await _readBody(res);
      if (res.statusCode != 200) return;
      final state = AgentsState.fromJson(jsonDecode(text));
      _set(
        _snapshot.value.copyWith(
          state: state,
          problem: _snapshot.value.problem,
        ),
      );
    } catch (_) {
      // The event stream will catch up on its own.
    }
  }

  @override
  void dispose() {
    _closed = true;
    _sleepTimer?.cancel();
    _offlineTimer?.cancel();
    if (_sleeping case final c? when !c.isCompleted) c.complete();
    if (_streamDone case final d? when !d.isCompleted) d.complete();
    unawaited(_sub?.cancel());
    _client?.close(force: true);
    _client = null;
  }
}
