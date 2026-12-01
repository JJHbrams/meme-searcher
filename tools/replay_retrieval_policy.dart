// Offline-only replay harness for the registered retrieval-policy holdout.
// Capture Naver HTML with tools/capture_naver_retrieval_policy.ps1 first; that
// separate, explicit command validates live provider documents before caching.
// Replay the exact saved HTML under another revision:
//   $env:MEME_RETRIEVAL_MODE='replay'
//   flutter test tools/replay_retrieval_policy.dart
//
// The artifact directory is intentionally inside build/ and contains public
// provider metadata only.  No user drawer, key, or media payload is reused.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:meme_searcher/core/device_app_services.dart';
import 'package:meme_searcher/core/catalog.dart';
import 'package:meme_searcher/core/local_library_store.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/query_plan.dart';
import 'package:meme_searcher/core/web_collectors.dart';

const _defaultOutput = 'build/retrieval-policy-eval/baseline';
const _holdoutManifestSha256 =
    '86c6031e2361d912a53903d69a4f949fee80685590027d56273ccc24ed0c34b2';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('replays the registered Naver holdout from validated fixtures', () async {
    final mode = Platform.environment['MEME_RETRIEVAL_MODE'] ?? 'replay';
    if (mode != 'replay') {
      throw ArgumentError(
        'This harness is offline-only. Capture with '
        'tools/capture_naver_retrieval_policy.ps1, then use '
        'MEME_RETRIEVAL_MODE=replay.',
      );
    }
    final root = Directory(
      Platform.environment['MEME_RETRIEVAL_OUTPUT'] ?? _defaultOutput,
    );
    final manifest = File('docs/experiments/retrieval-policy-holdout.json');
    final holdoutText = await manifest.readAsString();
    final manifestSha256 = _portableSha256(holdoutText);
    if (manifestSha256 != _holdoutManifestSha256) {
      throw StateError(
        'Registered holdout manifest hash mismatch: expected '
        '$_holdoutManifestSha256, got $manifestSha256.',
      );
    }
    final holdout = jsonDecode(holdoutText) as Map<String, dynamic>;
    final inputCache = Directory(
      Platform.environment['MEME_RETRIEVAL_INPUT_CACHE'] ??
          '${root.path}${Platform.pathSeparator}naver-html',
    );
    await root.create(recursive: true);
    if (Platform.environment['MEME_RETRIEVAL_PLAN_ONLY'] == '1') {
      final planner = QueryPlanner(MemeCatalog.bundled);
      final queries = (holdout['queries']! as List<dynamic>).map((item) {
        final query = Map<String, dynamic>.from(item as Map);
        final plan = planner.plan(
          SearchRequest(
            query: query['query']! as String,
            scope: SearchScope.web,
          ),
        );
        return {
          'id': query['id'],
          'submittedQuery': query['query'],
          'naverQuery': plan.naverQuery,
        };
      }).toList();
      await File('${root.path}${Platform.pathSeparator}naver-query-plan.json')
          .writeAsString(
            const JsonEncoder.withIndent('  ').convert({'queries': queries}),
          );
      return;
    }
    // This mock makes DeviceAppServices record Google as unconfigured. It never
    // reads a real secure-storage entry or invokes SerpApi.
    // This opt-in flutter_test entry point lives in tools/ to keep it out of
    // the default suite and must always use isolated credential storage.
    // ignore: invalid_use_of_visible_for_testing_member
    FlutterSecureStorage.setMockInitialValues({});

    final client = _CachedNaverClient(inputCache);
    final collector = NaverImageCollector(client: client);
    final results = <Map<String, Object?>>[];
    final failures = <String>[];
    for (final item in holdout['queries']! as List<dynamic>) {
      final query = Map<String, dynamic>.from(item as Map);
      final calls = <Map<String, Object?>>[];
      final isolated = await Directory.systemTemp.createTemp(
        'meme-retrieval-${query['id']}-',
      );
      try {
        final store = await LocalLibraryStore.open(directory: isolated);
        final app = DeviceAppServices(
          store: store,
          naverSearch: (plan) async {
            final cache = await client.loadCachedHtml(plan.naverQuery);
            calls.add({
              'query': plan.naverQuery,
              'relaxedDialogue': plan.relaxedDialogue,
              'literalNaverRetry': plan.literalNaverRetry,
              'input': cache.fileName,
              'inputSha256': cache.sha256,
              'fixture': cache.kind.name,
              'rawCandidates': _rawCandidates(cache.html),
            });
            return collector(plan);
          },
        );
        await app.initialize();
        final candidateTrace =
            Platform.environment['MEME_RETRIEVAL_CANDIDATE_TRACE'] == '1';
        final response = await app.search(
          SearchRequest(
            query: query['query']! as String,
            scope: SearchScope.web,
            trace: candidateTrace,
          ),
        );
        final naverAttempts = response.attempts
            .where((attempt) => attempt.engine == 'naver')
            .toList();
        final unavailable =
            naverAttempts.isNotEmpty &&
            naverAttempts.every(
              (attempt) =>
                  attempt.status != 'ok' &&
                  client.wasUnavailable(attempt.query),
            );
        if (!unavailable &&
            (naverAttempts.isEmpty ||
                naverAttempts.any((attempt) => attempt.status != 'ok') ||
                calls.isEmpty)) {
          failures.add(
            '${query['id']}: ${naverAttempts.map(_attemptJson).toList()}',
          );
        }
        results.add({
          'id': query['id'],
          'intent': query['intent'],
          'query': query['query'],
          'attempts': response.attempts.map(_attemptJson).toList(),
          'providerStatus': unavailable
              ? 'unavailable-${client.unavailableKindFor(naverAttempts)}'
              : 'ok',
          'naverCalls': calls,
          'top3': response.assets.take(3).map(_assetJson).toList(),
          'resultCount': response.assets.length,
          'message': response.message,
          'error': response.error,
          if (candidateTrace)
            'traceSummary': _traceSummary(
              await app.recentSearchTraces(limit: 1),
            ),
        });
      } finally {
        // A fresh temp drawer is used for every query. It contains only seeded
        // assets and must not become an accidental test fixture.
        if (await isolated.exists()) await isolated.delete(recursive: true);
      }
    }
    final artifact = <String, Object?>{
      'schema': 1,
      'mode': mode,
      'baseline': holdout['baseline'],
      'holdoutManifestSha256': manifestSha256,
      'registeredBeforeCollection': holdout['registeredBeforeCollection'],
      'provider': 'naver',
      'google': 'explicitly-unconfigured',
      'inputCache': inputCache.path.replaceAll('\\', '/'),
      'results': results,
    };
    await File('${root.path}${Platform.pathSeparator}results-$mode.json')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(artifact));
    if (failures.isNotEmpty) {
      throw StateError('Naver capture/replay failures: ${failures.join('; ')}');
    }
  });
}

Map<String, Object?> _attemptJson(SearchAttempt attempt) => {
  'engine': attempt.engine,
  'status': attempt.status,
  'query': attempt.query,
  'count': attempt.count,
  'failure': attempt.failure?.name,
};

Map<String, Object?> _assetJson(MemeAsset asset) => {
  'title': asset.title,
  'original': asset.originalUrl,
  'thumbnail': asset.previewUrl,
  'source': asset.sourceUrl,
  'format': asset.displayFormat,
  'providerRank': asset.providerRanks['naver'],
};

/// Candidate-only aggregate. Never emit candidate IDs before blind labeling.
Map<String, Object?> _traceSummary(List<dynamic> traces) {
  if (traces.isEmpty) return const {'status': 'missing'};
  final trace = traces.single;
  final ranked = (trace.rankedCandidates as List<String>);
  return {
    'status': 'recorded',
    'eventCounts': trace.eventCounts,
    'providerPasses': [
      for (final pass in trace.providers)
        {
          'pass': pass['pass'],
          'cacheHit': pass['cacheHit'],
          'counts': pass['counts'],
        },
    ],
    'rankedCount': ranked.length,
    'rankedCandidateSha256': sha256
        .convert(utf8.encode(ranked.join('\n')))
        .toString(),
  };
}

class _CachedNaverClient extends http.BaseClient {
  _CachedNaverClient(this.directory);

  final Directory directory;
  final Map<String, _FixtureKind> _unavailable = {};

  bool wasUnavailable(String query) => _unavailable.containsKey(query);

  String unavailableKindFor(Iterable<SearchAttempt> attempts) {
    final kinds = attempts
        .map((attempt) => _unavailable[attempt.query])
        .whereType<_FixtureKind>()
        .map((kind) => kind.name)
        .toSet();
    return kinds.length == 1 ? kinds.single : 'mixed';
  }

  Future<_CachedHtml> loadCachedHtml(String query) async {
    final digest = sha256.convert(utf8.encode(query)).toString();
    final file = File('${directory.path}${Platform.pathSeparator}$digest.html');
    if (!await file.exists()) {
      _unavailable[query] = _FixtureKind.missing;
      throw StateError(
        'Missing cached Naver HTML for "$query"; run '
        'tools/capture_naver_retrieval_policy.ps1 outside this harness.',
      );
    }
    final html = await file.readAsString();
    final kind = _fixtureKind(html);
    if (kind == _FixtureKind.restricted || kind == _FixtureKind.invalid) {
      _unavailable[query] = kind;
      throw StateError('Cached Naver fixture is ${kind.name} for "$query".');
    }
    return _CachedHtml(file.path, html, _portableSha256(html), kind);
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.host != 'search.naver.com' ||
        request.url.path != '/search.naver') {
      throw StateError(
        'Only Naver image HTML may be requested by this harness.',
      );
    }
    final cached = await loadCachedHtml(
      request.url.queryParameters['query'] ?? '',
    );
    return http.StreamedResponse(
      Stream.value(utf8.encode(cached.html)),
      200,
      headers: const {'content-type': 'text/html; charset=utf-8'},
      request: request,
    );
  }
}

class _CachedHtml {
  const _CachedHtml(this.path, this.html, this.sha256, this.kind);
  final String path;
  final String html;
  final String sha256;
  final _FixtureKind kind;
  String get fileName => path.split(Platform.pathSeparator).last;
}

enum _FixtureKind { rows, genuineZero, missing, restricted, invalid }

String _portableSha256(String value) => sha256
    .convert(utf8.encode(value.replaceAll('\r\n', '\n').replaceAll('\r', '\n')))
    .toString();

_FixtureKind _fixtureKind(String html) {
  final lower = html.toLowerCase();
  if (const [
    '비정상적인 접근',
    '자동입력 방지',
    '자동화된 접근',
    '접근이 일시적으로 제한',
  ].any((text) => lower.contains(text))) {
    return _FixtureKind.restricted;
  }
  if (RegExp(r'검색 이용이.{0,15}제한').hasMatch(lower)) {
    return _FixtureKind.restricted;
  }
  // A marker alone is not enough: malformed HTML/JSON must not become an
  // apparently valid replay fixture. This parses provider rows only; it does
  // not rank, filter, or otherwise inspect any search outcome.
  if (_rawCandidates(html).isNotEmpty) return _FixtureKind.rows;
  // This is the known Naver genuine-zero shape. It is intentionally checked
  // before parsing/ranking candidates, so an empty result stays a valid input.
  if (const ['검색결과가 없습니다', '검색 결과가 없습니다'].any(lower.contains)) {
    return _FixtureKind.genuineZero;
  }
  return _FixtureKind.invalid;
}

List<Map<String, Object?>> _rawCandidates(String html) {
  final values = <Map<String, Object?>>[];
  final seen = <String>{};
  for (final match in RegExp(r'"originalUrl"\s*:').allMatches(html)) {
    final start = html.lastIndexOf('{', match.start);
    if (start < 0) continue;
    final object = _jsonObjectAt(html, start);
    if (object == null) continue;
    try {
      final value = Map<String, dynamic>.from(jsonDecode(object) as Map);
      final original = value['originalUrl'] as String?;
      if (original == null || !seen.add(original)) continue;
      values.add({
        'title': value['title'] ?? value['writerTitle'],
        'original': original,
        'thumbnail':
            value['viewerThumb'] ?? value['thumb332'] ?? value['thumb280'],
        'source': value['link'],
        'format': value['iconInfo'],
      });
    } on FormatException {
      // Provider HTML can embed partial JSON-like snippets; skip only that row.
    }
  }
  return values;
}

String? _jsonObjectAt(String value, int start) {
  var depth = 0;
  var quoted = false;
  var escaped = false;
  for (var index = start; index < value.length; index++) {
    final char = value[index];
    if (quoted) {
      if (escaped) {
        escaped = false;
      } else if (char == r'\') {
        escaped = true;
      } else if (char == '"') {
        quoted = false;
      }
      continue;
    }
    if (char == '"') {
      quoted = true;
    } else if (char == '{') {
      depth++;
    } else if (char == '}' && --depth == 0) {
      return value.substring(start, index + 1);
    }
  }
  return null;
}
