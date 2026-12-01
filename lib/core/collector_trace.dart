import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'models.dart';
import 'ranking_service.dart';
import 'search_trace.dart' show sanitizeTraceText;

/// A privacy-safe raw-provider row outcome. URLs, HTML, and credentials are
/// never retained: [candidateId] is opaque and title/host evidence is bounded.
class CollectorTraceEvent {
  const CollectorTraceEvent({
    required this.engine,
    required this.rawRank,
    required this.pass,
    required this.outcome,
    this.candidateId,
    this.title,
    this.sourceHost,
    this.count = 1,
  });

  final String engine;
  final int rawRank;
  final int pass;
  final String outcome;
  final String? candidateId;
  final String? title;
  final String? sourceHost;

  /// Aggregates matching events after the bounded sample limit is reached.
  final int count;
}

typedef CollectorTraceCallback = void Function(CollectorTraceEvent event);

class _CollectorTraceScope {
  _CollectorTraceScope(this.callback);

  final CollectorTraceCallback callback;

  void add(CollectorTraceEvent event) {
    _deliver(event);
  }

  void _deliver(CollectorTraceEvent event) {
    try {
      callback(event);
    } catch (_) {
      // Diagnostics must not change a successful search.
    }
  }
}

/// Async-zone scoped collector diagnostics. Emits outside a capture scope are
/// intentionally no-ops, preventing cross-search leakage.
class CollectorTrace {
  static final Object _scopeKey = Object();

  static Future<T> capture<T>(
    FutureOr<T> Function() action, {
    required CollectorTraceCallback onEvent,
  }) => runZoned<Future<T>>(
    () async => await action(),
    zoneValues: {_scopeKey: _CollectorTraceScope(onEvent)},
  );

  static void emit(CollectorTraceEvent event) {
    final scope = Zone.current[_scopeKey];
    if (scope is _CollectorTraceScope) scope.add(event);
  }
}

/// Uses the same raw canonical identity as ranking, but stores only its hash.
String collectorTraceId(MemeAsset asset) =>
    sha256.convert(utf8.encode(RankingService.candidateKey(asset))).toString();

String? collectorTraceText(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  return sanitizeTraceText(value);
}

String? collectorTraceSourceHost(String? value) {
  final host = Uri.tryParse(value ?? '')?.host.toLowerCase() ?? '';
  return host.isEmpty ? null : host;
}

void traceCollectedCandidate(
  MemeAsset asset, {
  required String engine,
  required int rawRank,
  required int pass,
  required String outcome,
}) => CollectorTrace.emit(
  CollectorTraceEvent(
    engine: engine,
    rawRank: rawRank,
    pass: pass,
    outcome: outcome,
    candidateId: collectorTraceId(asset),
    title: collectorTraceText(asset.title),
    sourceHost: collectorTraceSourceHost(asset.sourceUrl ?? asset.originalUrl),
  ),
);
