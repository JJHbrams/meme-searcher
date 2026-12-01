import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:crypto/crypto.dart';

import 'models.dart';

/// What happened to a candidate between provider collection and the final
/// ranked list. Diagnostics only; recording it never changes ranking.
enum CandidateTraceStage {
  collected,
  hiddenSource,
  dedupedAway,
  filteredOut,
  ranked,
  localMismatch,
}

String traceKeyFromCanonical(String canonical) =>
    sha256.convert(utf8.encode(canonical)).toString();

/// Truncates and strips control characters from a query or title before it
/// is ever written to the local trace sink.
String sanitizeTraceText(String value, {int maxLength = 160}) {
  final cleaned = value
      .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '[link]')
      .replaceAll(RegExp(r'[\r\n\t\u0000-\u001f]+'), ' ')
      .trim();
  return cleaned.length > maxLength ? cleaned.substring(0, maxLength) : cleaned;
}

/// One candidate's lineage event: where it came from, what happened to it,
/// and (once ranking finishes) its final position.
class CandidateTraceEvent {
  const CandidateTraceEvent({
    required this.candidateKey,
    required this.engine,
    required this.stage,
    this.reason,
    this.position,
    this.title,
    this.pass = 1,
  });

  final String candidateKey;
  final String engine;
  final CandidateTraceStage stage;
  final String? reason;
  final int? position;
  final String? title;
  final int pass;

  CandidateTraceEvent forStorage() => CandidateTraceEvent(
    candidateKey: traceKeyFromCanonical(candidateKey),
    engine: engine,
    stage: stage,
    reason: reason,
    position: position,
    title: title,
    pass: pass,
  );

  CandidateTraceEvent onRetry() => CandidateTraceEvent(
    candidateKey: candidateKey,
    engine: engine,
    stage: stage,
    reason: reason,
    position: position,
    title: title,
    pass: 2,
  );

  Map<String, Object?> toJson() => {
    'candidateKey': candidateKey,
    'engine': engine,
    'stage': stage.name,
    'pass': pass,
    if (reason != null) 'reason': reason,
    if (position != null) 'position': position,
    if (title != null) 'title': title,
  };

  static CandidateTraceEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final stage = _parseStage(raw['stage']);
    final candidateKey = raw['candidateKey'];
    final engine = raw['engine'];
    if (stage == null || candidateKey is! String || engine is! String) {
      return null;
    }
    return CandidateTraceEvent(
      candidateKey: candidateKey,
      engine: engine,
      stage: stage,
      pass: raw['pass'] as int? ?? 1,
      reason: raw['reason'] as String?,
      position: (raw['position'] as num?)?.toInt(),
      title: raw['title'] as String?,
    );
  }

  static CandidateTraceStage? _parseStage(Object? value) {
    for (final stage in CandidateTraceStage.values) {
      if (stage.name == value) return stage;
    }
    return null;
  }
}

/// A provider's outcome for one search, independent of whether any of its
/// candidates survived ranking. Keeps failed and quota-limited providers
/// visible in the recorded lineage, not just successful ones.
class TraceAttempt {
  const TraceAttempt({
    required this.engine,
    required this.status,
    required this.count,
    this.failure,
  });

  final String engine;
  final String status;
  final int count;
  final String? failure;

  factory TraceAttempt.fromSearchAttempt(SearchAttempt attempt) => TraceAttempt(
    engine: attempt.engine,
    status: attempt.status,
    count: attempt.count,
    failure: attempt.failure?.name,
  );

  Map<String, Object?> toJson() => {
    'engine': engine,
    'status': status,
    'count': count,
    if (failure != null) 'failure': failure,
  };

  static TraceAttempt? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final engine = raw['engine'];
    final status = raw['status'];
    if (engine is! String || status is! String) return null;
    return TraceAttempt(
      engine: engine,
      status: status,
      count: (raw['count'] as num?)?.toInt() ?? 0,
      failure: raw['failure'] as String?,
    );
  }
}

/// Local diagnostic snapshot with full outcome counts and bounded samples.
class SearchTraceRecord {
  const SearchTraceRecord({
    required this.recordedAt,
    required this.query,
    required this.categories,
    required this.attempts,
    required this.events,
    required this.rankedCandidates,
    this.providers = const [],
    this.eventCounts = const {},
  });

  final DateTime recordedAt;
  final String query;
  final List<String> categories;
  final List<TraceAttempt> attempts;
  final List<CandidateTraceEvent> events;
  final List<String> rankedCandidates;
  final List<Map<String, dynamic>> providers;
  final Map<String, int> eventCounts;

  Map<String, Object?> toJson() => {
    'recordedAt': recordedAt.toIso8601String(),
    'query': query,
    'categories': categories,
    'attempts': attempts.map((attempt) => attempt.toJson()).toList(),
    'events': events.map((event) => event.toJson()).toList(),
    'rankedCandidates': rankedCandidates,
    'providers': providers,
    'eventCounts': eventCounts,
    'omittedEvents': max(
      0,
      eventCounts.values.fold<int>(0, (a, b) => a + b) - events.length,
    ),
  };

  static SearchTraceRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final recordedAt = DateTime.tryParse(raw['recordedAt'] as String? ?? '');
    final query = raw['query'];
    if (recordedAt == null || query is! String) return null;
    final rawAttempts = raw['attempts'];
    final rawEvents = raw['events'];
    final rawCandidates = raw['rankedCandidates'];
    final rawCategories = raw['categories'];
    return SearchTraceRecord(
      providers: (raw['providers'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList(),
      eventCounts: Map<String, int>.from(
        raw['eventCounts'] as Map? ?? const {},
      ),
      recordedAt: recordedAt,
      query: query,
      categories: rawCategories is List
          ? rawCategories.whereType<String>().toList()
          : const [],
      attempts: rawAttempts is List
          ? rawAttempts
                .map(TraceAttempt.fromJson)
                .whereType<TraceAttempt>()
                .toList()
          : const [],
      events: rawEvents is List
          ? rawEvents
                .map(CandidateTraceEvent.fromJson)
                .whereType<CandidateTraceEvent>()
                .toList()
          : const [],
      rankedCandidates: rawCandidates is List
          ? rawCandidates.whereType<String>().toList()
          : const [],
    );
  }
}

/// Local diagnostics for the most recent [maxRecords] traced searches.
class SearchTraceStore {
  SearchTraceStore._(this._file, this._records);

  static const _fileName = 'search-trace-v1.json';
  static const _version = 1;
  static const maxRecords = 30;

  final File _file;
  List<SearchTraceRecord> _records;
  Future<void> _commitTail = Future.value();

  static Future<SearchTraceStore> open(Directory directory) async {
    final file = File('${directory.path}${Platform.pathSeparator}$_fileName');
    var records = <SearchTraceRecord>[];
    try {
      if (await file.exists() && await file.length() <= 24 * 1024 * 1024) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map &&
            raw['version'] == _version &&
            raw['records'] is List) {
          records = (raw['records'] as List)
              .map(SearchTraceRecord.fromJson)
              .whereType<SearchTraceRecord>()
              .toList();
        }
      }
    } catch (_) {
      /* Discard an unreadable or incompatible diagnostic file. */
    }
    return SearchTraceStore._(file, records);
  }

  /// Most recent records first, for diagnostic replay.
  List<SearchTraceRecord> recent({int limit = 5}) =>
      _records.reversed.take(limit).toList(growable: false);

  Future<void> record(SearchTraceRecord entry) {
    final commit = _commitTail.then((_) async {
      final next = [..._records, entry];
      if (next.length > maxRecords) {
        next.removeRange(0, next.length - maxRecords);
      }
      await _save(next);
      _records = next;
    });
    _commitTail = commit.catchError((_) {});
    return commit;
  }

  Future<void> _save(List<SearchTraceRecord> records) async {
    await _file.parent.create(recursive: true);
    final encoded = jsonEncode({
      'version': _version,
      'records': records.map((record) => record.toJson()).toList(),
    });
    final temporary = File(
      '${_file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temporary.writeAsString(encoded, flush: true);
      await temporary.rename(_file.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}
