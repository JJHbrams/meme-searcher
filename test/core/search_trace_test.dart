import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/core/search_trace.dart';

void main() {
  late Directory temporaryRoot;

  setUp(() async {
    temporaryRoot = await Directory.systemTemp.createTemp(
      'meme-searcher-trace-test-',
    );
  });

  tearDown(() async {
    if (await temporaryRoot.exists()) {
      await temporaryRoot.delete(recursive: true);
    }
  });

  SearchTraceRecord record(String query, {DateTime? at}) => SearchTraceRecord(
    recordedAt: at ?? DateTime(2026, 1, 1),
    query: query,
    categories: const ['originalScene'],
    attempts: const [
      TraceAttempt(engine: 'google', status: 'ok', count: 3),
      TraceAttempt(
        engine: 'naver',
        status: 'failed',
        count: 0,
        failure: 'quotaExceeded',
      ),
    ],
    events: const [
      CandidateTraceEvent(
        candidateKey: 'https://x.test/a.gif',
        engine: 'google',
        stage: CandidateTraceStage.collected,
        title: 'a title',
      ),
      CandidateTraceEvent(
        candidateKey: 'https://x.test/a.gif',
        engine: 'google',
        stage: CandidateTraceStage.ranked,
        position: 0,
      ),
    ],
    rankedCandidates: const ['https://x.test/a.gif'],
  );

  test('sanitizes trace text and bounds its length', () {
    expect(sanitizeTraceText('  hello \n\tworld  '), 'hello  world');
    expect(sanitizeTraceText('x' * 300).length, 160);
    expect(
      sanitizeTraceText('clip https://cdn.example/path?private=value'),
      'clip [link]',
    );
  });

  test('retry events retain their pass but never persist full image URLs', () {
    const event = CandidateTraceEvent(
      candidateKey: 'https://example.test/raw?token=PRIVATE',
      engine: 'naver',
      stage: CandidateTraceStage.filteredOut,
    );
    final stored = event.onRetry().forStorage().toJson();
    expect(stored['candidateKey'], matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(stored.toString(), isNot(contains('PRIVATE')));
    expect(CandidateTraceEvent.fromJson(stored)?.pass, 2);
  });

  test('round-trips a record through JSON', () async {
    final store = await SearchTraceStore.open(temporaryRoot);
    await store.record(record('테스트 질의'));
    final reopened = await SearchTraceStore.open(temporaryRoot);
    final recent = reopened.recent();
    expect(recent, hasLength(1));
    expect(recent.single.query, '테스트 질의');
    expect(recent.single.categories, ['originalScene']);
    expect(recent.single.attempts.map((a) => a.engine), ['google', 'naver']);
    expect(recent.single.events, hasLength(2));
    expect(recent.single.rankedCandidates, ['https://x.test/a.gif']);
  });

  test('a failed provider stays visible in a persisted attempt', () async {
    final store = await SearchTraceStore.open(temporaryRoot);
    await store.record(record('질의'));
    final reopened = await SearchTraceStore.open(temporaryRoot);
    final naver = reopened.recent().single.attempts.firstWhere(
      (a) => a.engine == 'naver',
    );
    expect(naver.status, 'failed');
    expect(naver.failure, 'quotaExceeded');
  });

  test('never persists more than the bounded record count', () async {
    final store = await SearchTraceStore.open(temporaryRoot);
    for (var i = 0; i < SearchTraceStore.maxRecords + 10; i++) {
      await store.record(record('query-$i', at: DateTime(2026, 1, 1 + i % 28)));
    }
    final reopened = await SearchTraceStore.open(temporaryRoot);
    expect(
      reopened.recent(limit: 1000),
      hasLength(SearchTraceStore.maxRecords),
    );
    // Newest first, and the oldest records were dropped to keep storage bounded.
    expect(reopened.recent(limit: 1000).first.query, 'query-39');
    expect(
      reopened.recent(limit: 1000).map((r) => r.query),
      isNot(contains('query-0')),
    );
  });

  test('recent() returns newest first and respects limit', () async {
    final store = await SearchTraceStore.open(temporaryRoot);
    await store.record(record('first'));
    await store.record(record('second'));
    expect(store.recent(limit: 1).single.query, 'second');
  });
}
