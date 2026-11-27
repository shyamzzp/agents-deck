// Each screen's own deck: how many tiles across and down, how thick the
// context ring is drawn, what the pages are called, what it feels like under
// a thumb.
//
// It is held here rather than on the screen that draws it. The Mac keeps one
// of these per paired device (`GET /v1/layout`), so a phone and a tablet are
// two decks and not one, and neither is set up from the screen itself.

import 'package:flutter/widgets.dart';

import 'artifacts_page.dart' show artifactKinds;
import 'haptics.dart';
import 'theme_catalogue.dart';
import 'widgets.dart';

/// How wide and tall a page may be set, as far as a saved file is concerned.
/// Below 2 a page is not a grid; 8 x 8 is 64 tiles, which only a tablet has
/// the room for.
const gridRange = [2, 3, 4, 5, 6, 7, 8];

/// The most a page may be set to on this device: 8 on a tablet, 7 on a phone.
/// 600 points of shortest side is the usual line between the two.
int gridMax(BuildContext context) =>
    MediaQuery.sizeOf(context).shortestSide >= 600 ? 8 : 7;

/// What a screen draws before anybody sets it up, and the deck it falls back
/// to when the Mac cannot be reached and nothing was cached. A tablet has the
/// room for 25 agents at once; a phone shows fewer, larger tiles, since the
/// point of the deck on a phone is reading it at a glance. The service keeps
/// the same two (internal/layout).
const defaultShape = DeckShape(5, 5);
const phoneShape = DeckShape(3, 5);

/// The deck a screen of this size starts from.
DeckShape defaultShapeFor(BuildContext context) =>
    MediaQuery.sizeOf(context).shortestSide >= 600 ? defaultShape : phoneShape;

/// How thick the context gauge around an agent card may be drawn, in points.
/// That line is the card's border and its context meter at once: the orange
/// fills it as the agent's context fills up. Belongs to the device showing
/// the deck rather than to the service.
const ringWidths = [1.0, 2.0, 3.0, 4.0, 6.0, 8.0];
const defaultRingWidth = 4.0;

/// The deck's shape: one shape for every page, and any page that wants its
/// own.
///
/// It is held this way, rather than as a list where the last entry repeats,
/// because the two read differently when a page is changed. In a list of one,
/// "page 1" is also every other page, so setting it sets them all. Here a page
/// is either its own or the default, and nothing else moves.
class DeckLayout {
  const DeckLayout({
    this.fallback = defaultShape,
    this.perPage = const {},
    this.attention,
    this.ring = defaultRingWidth,
    this.theme,
    this.titles = const {},
    this.haptics = const HapticSettings(on: true),
    this.artifactKind = '',
    this.stored = true,
  });

  /// Every page that has not been given its own shape.
  final DeckShape fallback;

  /// By page index, 0 first. Never holds a shape equal to [fallback]: that is
  /// not an override, it is the default, and keeping it would leave a page
  /// pinned behind later changes to the default.
  final Map<int, DeckShape> perPage;

  /// The "Needs you" screen's own shape, or null to follow [fallback].
  final DeckShape? attention;

  /// How thick the context gauge around each card is drawn, in points.
  final double ring;

  /// The chosen iTerm2 colour scheme by name, or null for the stock deck.
  final String? theme;

  /// What each page is called, by index; -1 is the "Needs you" screen. A page
  /// with no name of its own is called "page N".
  final Map<int, String> titles;

  /// What the deck feels like on this device. On by default here: a phone
  /// has a taptic engine and the deck is prodded without looking at it.
  final HapticSettings haptics;

  /// Which kind the artifacts page is showing: one of [artifactKinds], "" for
  /// all of them. Kept here so the page opens on the same one next time.
  final String artifactKind;

  /// Whether this deck was set up on the Mac, or is only the default for the
  /// screen. False lets a screen that kept its own layout before they lived
  /// on the Mac hand that layout over, once. Not written to the file: it is
  /// about where the deck came from, not what it is.
  final bool stored;

  DeckShape shapeOf(int page) => perPage[page] ?? fallback;

  /// The "Needs you" screen, which is a page you swipe to like any other even
  /// though the deck does not number it.
  DeckShape get attentionShape => attention ?? fallback;

  DeckLayout withAttention(DeckShape shape) => DeckLayout(
    fallback: fallback,
    perPage: perPage,
    attention: shape == fallback ? null : shape,
    ring: ring,
    theme: theme,
    titles: titles,
    haptics: haptics,
    artifactKind: artifactKind,
  );

  DeckLayout withRing(double width) => DeckLayout(
    fallback: fallback,
    perPage: perPage,
    attention: attention,
    ring: ringWidths.contains(width) ? width : ring,
    theme: theme,
    titles: titles,
    haptics: haptics,
    artifactKind: artifactKind,
  );

  /// With a page set to [shape], or back to the default when they are equal.
  DeckLayout withPage(int page, DeckShape shape) {
    final next = {...perPage};
    if (shape == fallback) {
      next.remove(page);
    } else {
      next[page] = shape;
    }
    return DeckLayout(
      fallback: fallback,
      perPage: next,
      attention: attention,
      ring: ring,
      theme: theme,
      titles: titles,
      haptics: haptics,
      artifactKind: artifactKind,
    );
  }

  /// With the default set to [shape]; any page that was overridden to exactly
  /// that stops being an override.
  DeckLayout withFallback(DeckShape shape) => DeckLayout(
    fallback: shape,
    perPage: {
      for (final e in perPage.entries)
        if (e.value != shape) e.key: e.value,
    },
    attention: attention == shape ? null : attention,
    ring: ring,
    theme: theme,
    titles: titles,
    haptics: haptics,
    artifactKind: artifactKind,
  );

  /// With the deck painted in the scheme called [name]; null is the stock
  /// deck, which is also what an unknown name falls back to.
  DeckLayout withTheme(String? name) => DeckLayout(
    fallback: fallback,
    perPage: perPage,
    attention: attention,
    ring: ring,
    theme: name == stockThemeName ? null : name,
    titles: titles,
    haptics: haptics,
    artifactKind: artifactKind,
  );

  /// With the artifacts page looking at one kind of thing.
  DeckLayout withArtifactKind(String kind) => DeckLayout(
    fallback: fallback,
    perPage: perPage,
    attention: attention,
    ring: ring,
    theme: theme,
    titles: titles,
    haptics: haptics,
    artifactKind: artifactKinds.contains(kind) ? kind : '',
  );

  /// With the haptics set as they have been changed.
  DeckLayout withHaptics(HapticSettings h) => DeckLayout(
    fallback: fallback,
    perPage: perPage,
    attention: attention,
    ring: ring,
    theme: theme,
    titles: titles,
    haptics: h,
  );

  /// With a page renamed, or back to its default name when [name] is empty.
  DeckLayout withTitle(int page, String name) {
    final next = {...titles};
    if (name.trim().isEmpty) {
      next.remove(page);
    } else {
      next[page] = name.trim();
    }
    return DeckLayout(
      fallback: fallback,
      perPage: perPage,
      attention: attention,
      ring: ring,
      theme: theme,
      titles: next,
      haptics: haptics,
      artifactKind: artifactKind,
    );
  }

  /// The shapes [AgentsApp] wants: one per page, the last repeating. The
  /// default goes last so every page past the overrides gets it.
  List<DeckShape> get pageShapes {
    if (perPage.isEmpty) return [fallback];
    final highest = perPage.keys.reduce((a, b) => a > b ? a : b);
    return [for (var p = 0; p <= highest + 1; p++) shapeOf(p)];
  }

  Map<String, Object?> toJson() => {
    'default': [fallback.columns, fallback.rows],
    if (attention case final a?) 'needsYou': [a.columns, a.rows],
    'ring': ring,
    if (artifactKind.isNotEmpty) 'artifacts': artifactKind,
    'theme': ?theme,
    if (titles.isNotEmpty)
      'titles': {for (final e in titles.entries) '${e.key}': e.value},
    // Only when they have been changed, as the page names are: a settings
    // file of defaults says nothing.
    if (haptics != const HapticSettings(on: true)) 'haptics': haptics.toJson(),
    'pages': {
      for (final e in perPage.entries)
        '${e.key}': [e.value.columns, e.value.rows],
    },
  };

  static Map<int, String> _titles(Object? j) {
    if (j is! Map) return const {};
    final out = <int, String>{};
    for (final e in j.entries) {
      final page = int.tryParse('${e.key}');
      final name = e.value;
      if (page != null && name is String && name.trim().isNotEmpty) {
        out[page] = name.trim();
      }
    }
    return out;
  }

  static DeckShape? _shape(Object? j) {
    if (j is! List || j.length != 2) return null;
    final c = j[0], r = j[1];
    if (c is! int || r is! int) return null;
    if (!gridRange.contains(c) || !gridRange.contains(r)) return null;
    return DeckShape(c, r);
  }

  static DeckLayout fromJson(Object? j) {
    if (j is! Map) return const DeckLayout();
    final fallback = _shape(j['default']) ?? defaultShape;
    final pages = <int, DeckShape>{};
    final raw = j['pages'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final page = int.tryParse('${e.key}');
        final shape = _shape(e.value);
        if (page != null && page >= 0 && shape != null && shape != fallback) {
          pages[page] = shape;
        }
      }
    }
    final att = _shape(j['needsYou']);
    final r = j['ring'];
    return DeckLayout(
      stored: j['stored'] != false,
      fallback: fallback,
      perPage: pages,
      attention: att == fallback ? null : att,
      ring: r is num && ringWidths.contains(r.toDouble())
          ? r.toDouble()
          : defaultRingWidth,
      theme: j['theme'] is String ? j['theme'] as String : null,
      titles: _titles(j['titles']),
      haptics: j['haptics'] == null
          ? const HapticSettings(on: true)
          : HapticSettings.fromJson(j['haptics']),
      artifactKind:
          j['artifacts'] is String && artifactKinds.contains(j['artifacts'])
          ? j['artifacts'] as String
          : '',
    );
  }
}
