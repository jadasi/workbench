/// Wearer preferences per agent endpoint (Phase D4, shell contract §2).
///
/// The wearer can set, per endpoint: the spaces that may show (any subset of
/// `interrupt`, `focus`, `glance`), quiet hours, and a mute. Preferences are
/// phone-only. An agent never receives the settings; it learns only their
/// effect, as a `ui.rendered` status (`deferred` for quiet hours, `muted`
/// for a mute or a hidden space) and the `ui.capabilities` preference
/// effect.
///
/// Rules, applied to a new render before it reaches the arbiter:
///
/// 1. A decision always shows. An agent may need consent, and a decision is
///    always an `interrupt`.
/// 2. Mute hides everything else (`muted`).
/// 3. A space the wearer did not allow hides its documents (`muted`).
///    Interrupt alerts obey this setting too.
/// 4. During quiet hours only an interrupt shows; every other space defers
///    (`deferred`). The agent re-sends when it still matters. Nothing is
///    held back and replayed later.
///
/// A preference change also reaches documents already admitted: the bridge
/// router removes an endpoint's non-decision documents that may no longer
/// show (the current surface, queued documents, and home-screen widgets)
/// when the wearer changes a setting and every 30 seconds while the HUD is
/// on, which is how a quiet-hours start takes effect. Each removal is told
/// to the agent as `muted` or `deferred`, and the document's revision is
/// forgotten so the agent can send it again. Removal is the agent-clear
/// path: no dismiss cool-down starts and no `ui.event` is sent. A quiet-hours
/// end restores nothing by itself.
///
/// Quiet hours are local wall-clock minutes. A range whose start is after
/// its end crosses midnight (22:00 to 07:00). Equal start and end means
/// quiet hours are off, so the range is never empty or the whole day by
/// accident.
///
/// Pure Dart, no Flutter imports. The clock is injectable.
library;

import 'dart:convert';

import 'hud_document.dart';

/// Quiet hours as minutes after local midnight.
final class HudQuietHours {
  const HudQuietHours({required this.startMinute, required this.endMinute});

  final int startMinute;
  final int endMinute;

  /// Whether the range is meaningful (start differs from end).
  bool get isRange => startMinute != endMinute;

  bool contains(DateTime local) {
    if (!isRange) {
      return false;
    }
    final minute = local.hour * 60 + local.minute;
    return startMinute < endMinute
        ? minute >= startMinute && minute < endMinute
        : minute >= startMinute || minute < endMinute;
  }

  @override
  bool operator ==(Object other) =>
      other is HudQuietHours &&
      other.startMinute == startMinute &&
      other.endMinute == endMinute;

  @override
  int get hashCode => Object.hash(startMinute, endMinute);
}

/// One endpoint's preferences. The defaults change nothing.
final class HudEndpointPreferences {
  const HudEndpointPreferences({
    this.allowedSpaces = const <HudSpace>{
      HudSpace.interrupt,
      HudSpace.focus,
      HudSpace.glance,
    },
    this.quietHours,
    this.quietHoursEnabled = false,
    this.muted = false,
    this.shareSpeech = false,
    this.followUp = false,
  });

  final Set<HudSpace> allowedSpaces;

  /// The configured range, kept while quiet hours are switched off.
  final HudQuietHours? quietHours;
  final bool quietHoursEnabled;
  final bool muted;

  /// Send this server everything the wearer says, not only what is
  /// addressed to one of its agents. Off unless the wearer turns it on.
  final bool shareSpeech;

  /// Right after this server answers, take the next utterance as a reply
  /// without "Hey". Off unless the wearer turns it on.
  final bool followUp;

  bool get isDefault =>
      allowedSpaces.length == HudSpace.values.length &&
      !quietHoursEnabled &&
      !muted &&
      !shareSpeech &&
      !followUp;

  HudEndpointPreferences copyWith({
    Set<HudSpace>? allowedSpaces,
    HudQuietHours? quietHours,
    bool? quietHoursEnabled,
    bool? muted,
    bool? shareSpeech,
    bool? followUp,
  }) => HudEndpointPreferences(
    allowedSpaces: allowedSpaces ?? this.allowedSpaces,
    quietHours: quietHours ?? this.quietHours,
    quietHoursEnabled: quietHoursEnabled ?? this.quietHoursEnabled,
    muted: muted ?? this.muted,
    shareSpeech: shareSpeech ?? this.shareSpeech,
    followUp: followUp ?? this.followUp,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'spaces': <String>[
      for (final space in HudSpace.values)
        if (allowedSpaces.contains(space)) space.name,
    ],
    'quietEnabled': quietHoursEnabled,
    if (quietHours != null) 'quietStart': quietHours!.startMinute,
    if (quietHours != null) 'quietEnd': quietHours!.endMinute,
    'muted': muted,
    if (shareSpeech) 'shareSpeech': true,
    if (followUp) 'followUp': true,
  };

  /// Reads one entry defensively; anything malformed falls back to the
  /// default for that field.
  static HudEndpointPreferences fromJson(Object? raw) {
    if (raw is! Map) {
      return const HudEndpointPreferences();
    }
    final spaces = raw['spaces'];
    final allowed = spaces is List
        ? <HudSpace>{
            for (final space in HudSpace.values)
              if (spaces.contains(space.name)) space,
          }
        : null;
    int? minute(Object? value) =>
        value is int && value >= 0 && value < 24 * 60 ? value : null;
    final start = minute(raw['quietStart']);
    final end = minute(raw['quietEnd']);
    return HudEndpointPreferences(
      allowedSpaces:
          allowed ??
          const <HudSpace>{
            HudSpace.interrupt,
            HudSpace.focus,
            HudSpace.glance,
          },
      quietHours: start == null || end == null
          ? null
          : HudQuietHours(startMinute: start, endMinute: end),
      quietHoursEnabled: raw['quietEnabled'] == true,
      muted: raw['muted'] == true,
      shareSpeech: raw['shareSpeech'] == true,
      followUp: raw['followUp'] == true,
    );
  }
}

/// What the preferences do to one new render.
enum HudPreferenceVerdict {
  /// Show it as usual.
  allow,

  /// Quiet hours hold it back; report `deferred`.
  deferred,

  /// A mute or a hidden space hides it; report `muted`.
  muted,
}

/// The wearer's preferences for every endpoint, keyed by the endpoint's
/// stable configured id.
final class HudPreferences {
  HudPreferences({DateTime Function()? now, this.onChanged})
    : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// Called after every change, so the owner can persist and refresh the
  /// capabilities each connected agent sees.
  void Function()? onChanged;

  final Map<String, HudEndpointPreferences> _byEndpoint =
      <String, HudEndpointPreferences>{};

  /// "Off the record": nothing is shared with any server until the wearer
  /// goes back on. Addressed requests still go. Persisted, so a restart
  /// never resumes sharing by itself.
  bool get sharingPaused => _sharingPaused;
  bool _sharingPaused = false;
  set sharingPaused(bool value) {
    if (value != _sharingPaused) {
      _sharingPaused = value;
      onChanged?.call();
    }
  }

  /// The wearer paused listening: audio from the glasses is discarded
  /// before it is stored, transcribed, or sent. Persisted, so a restart or
  /// reconnect never starts listening again by itself.
  bool get micsPaused => _micsPaused;
  bool _micsPaused = false;
  set micsPaused(bool value) {
    if (value != _micsPaused) {
      _micsPaused = value;
      onChanged?.call();
    }
  }

  /// Show a request to an agent on the glasses while it is being said.
  bool get liveDrafts => _liveDrafts;
  bool _liveDrafts = true;
  set liveDrafts(bool value) {
    if (value != _liveDrafts) {
      _liveDrafts = value;
      onChanged?.call();
    }
  }

  /// Upper bound on stored endpoints, matching the endpoint limit.
  static const int maxEndpoints = 8;

  HudEndpointPreferences forEndpoint(String endpointId) =>
      _byEndpoint[endpointId] ?? const HudEndpointPreferences();

  void set(String endpointId, HudEndpointPreferences preferences) {
    if (preferences.isDefault && preferences.quietHours == null) {
      _byEndpoint.remove(endpointId);
    } else if (_byEndpoint.containsKey(endpointId) ||
        _byEndpoint.length < maxEndpoints) {
      _byEndpoint[endpointId] = preferences;
    } else {
      return;
    }
    onChanged?.call();
  }

  /// Forgets endpoints that are no longer configured.
  void pruneTo(Set<String> configuredEndpointIds) {
    final before = _byEndpoint.length;
    _byEndpoint.removeWhere((id, _) => !configuredEndpointIds.contains(id));
    if (_byEndpoint.length != before) {
      onChanged?.call();
    }
  }

  bool _quietNow(HudEndpointPreferences prefs) =>
      prefs.quietHoursEnabled && (prefs.quietHours?.contains(_now()) ?? false);

  /// The verdict for a new render of [document] from [endpointId].
  HudPreferenceVerdict verdictFor(String endpointId, HudDocument document) {
    final prefs = forEndpoint(endpointId);
    if (document.hasDecision) {
      return HudPreferenceVerdict.allow;
    }
    if (prefs.muted) {
      return HudPreferenceVerdict.muted;
    }
    final space = document.effectiveSpace;
    if (!prefs.allowedSpaces.contains(space)) {
      return HudPreferenceVerdict.muted;
    }
    if (_quietNow(prefs) && space != HudSpace.interrupt) {
      return HudPreferenceVerdict.deferred;
    }
    return HudPreferenceVerdict.allow;
  }

  /// The effect `ui.capabilities` reports for [endpointId], and the spaces
  /// that can show right now.
  ({String effect, List<String> allowedSpaces}) effectFor(String endpointId) {
    final prefs = forEndpoint(endpointId);
    if (prefs.muted) {
      return (effect: 'muted', allowedSpaces: const <String>[]);
    }
    final quiet = _quietNow(prefs);
    final visible = <String>[
      for (final space in HudSpace.values)
        if (prefs.allowedSpaces.contains(space) &&
            (!quiet || space == HudSpace.interrupt))
          space.name,
    ];
    final effect = quiet
        ? 'quietHours'
        : prefs.allowedSpaces.length < HudSpace.values.length
        ? 'restricted'
        : 'none';
    return (effect: effect, allowedSpaces: visible);
  }

  String encode() => jsonEncode(<String, Object?>{
    'version': 1,
    if (_sharingPaused) 'sharingPaused': true,
    if (_micsPaused) 'micsPaused': true,
    if (!_liveDrafts) 'liveDrafts': false,
    'endpoints': <String, Object?>{
      for (final entry in _byEndpoint.entries) entry.key: entry.value.toJson(),
    },
  });

  /// Loads [text] (as produced by [encode]); malformed input loads nothing.
  void load(String? text) {
    _byEndpoint.clear();
    _sharingPaused = false;
    _micsPaused = false;
    _liveDrafts = true;
    if (text == null || text.isEmpty || text.length > 64 * 1024) {
      return;
    }
    try {
      final root = jsonDecode(text);
      if (root is! Map || root['version'] != 1 || root['endpoints'] is! Map) {
        return;
      }
      _sharingPaused = root['sharingPaused'] == true;
      _micsPaused = root['micsPaused'] == true;
      _liveDrafts = root['liveDrafts'] != false;
      for (final entry in (root['endpoints'] as Map).entries) {
        if (entry.key is String && _byEndpoint.length < maxEndpoints) {
          _byEndpoint[entry.key as String] = HudEndpointPreferences.fromJson(
            entry.value,
          );
        }
      }
    } on Object {
      _byEndpoint.clear();
    }
  }
}
