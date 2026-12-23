/// One connected phone: revision tracking, render feedback, and decisions.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_document.dart' show HudDocument;

/// The newest `ui.capabilities` contract revision that understands `wake`.
const int wakeContractRevision = 13;

final class PhoneLink {
  PhoneLink(this.socket);

  final WebSocket socket;

  int contractRevision = 0;
  bool sliceMode = false;

  final Map<String, Completer<Map<String, dynamic>>> _rendered =
      <String, Completer<Map<String, dynamic>>>{};
  final Map<String, Completer<Map<String, dynamic>>> _decisions =
      <String, Completer<Map<String, dynamic>>>{};

  static int _lastRevision = 0;

  /// Revisions only ever increase, across restarts of the gateway too.
  static int nextRevision() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return _lastRevision = now > _lastRevision ? now : _lastRevision + 1;
  }

  bool get isOpen => socket.readyState == WebSocket.open;

  void send(Map<String, Object?> message) {
    if (isOpen) {
      socket.add(jsonEncode(message));
    }
  }

  /// Sends `ui.render` and returns the phone's first `ui.rendered` for it, or
  /// a `status: unconfirmed` map after [timeout].
  Future<Map<String, dynamic>> render(
    Map<String, Object?> document, {
    bool wake = false,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final id = document['documentId']! as String;
    if (!sliceMode) {
      return <String, dynamic>{'status': 'rejected', 'warnings': ['hud-off']};
    }
    final revision = nextRevision();
    final completer = Completer<Map<String, dynamic>>();
    _rendered.remove(id)?.complete(<String, dynamic>{'status': 'superseded'});
    _rendered[id] = completer;
    send(<String, Object?>{
      'type': 'ui.render',
      'documentId': id,
      'revision': revision,
      'doc': <String, Object?>{
        ...document,
        'revision': revision,
        if (wake && contractRevision >= wakeContractRevision) 'wake': true,
      },
    });
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _rendered.remove(id);
        return <String, dynamic>{'status': 'unconfirmed'};
      },
    );
  }

  void clear(String documentId) {
    send(<String, Object?>{'type': 'ui.clear', 'documentId': documentId});
  }

  /// Sends a decision and waits for the wearer's answer. Null means the
  /// deadline passed with no answer, which is never a yes.
  Future<Map<String, dynamic>?> decide(
    Map<String, Object?> request,
    String decisionId,
    Duration ttl,
  ) async {
    final completer = Completer<Map<String, dynamic>>();
    _decisions[decisionId] = completer;
    send(request);
    try {
      return await completer.future.timeout(ttl + const Duration(seconds: 2));
    } on TimeoutException {
      return null;
    } finally {
      _decisions.remove(decisionId);
    }
  }

  void onRendered(Map<String, dynamic> message) {
    final id = message['documentId'];
    if (id is String) {
      _rendered.remove(id)?.complete(message);
    }
  }

  void onDecision(Map<String, dynamic> message) {
    final id = message['decisionId'];
    if (id is String) {
      final completer = _decisions[id];
      if (completer != null && !completer.isCompleted) {
        completer.complete(message);
      }
    }
  }
}

/// Cuts [text] to fit the phone's document text budget, on a rune boundary.
String clipUtf8(String text, int maximumBytes) {
  if (utf8.encode(text).length <= maximumBytes) {
    return text;
  }
  final out = StringBuffer();
  var used = 3;
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    used += utf8.encode(char).length;
    if (used > maximumBytes) {
      break;
    }
    out.write(char);
  }
  return '${out.toString().trimRight()}…';
}

/// Room left for body text beside a header in one document.
const int maximumBodyBytes = HudDocument.maximumTextBytes - 200;
