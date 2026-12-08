import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:meme_searcher/core/catalog.dart';
import 'package:meme_searcher/core/collector_trace.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/query_plan.dart';
import 'package:meme_searcher/core/ranking_service.dart';
import 'package:meme_searcher/core/web_collectors.dart';

QueryPlan plan({
  MediaFilter filter = MediaFilter.all,
  String words = 'approved',
  List<String> coreTerms = const [],
  List<String> contextTerms = const [],
  List<String> requiredContext = const [],
  List<String> tagTerms = const [],
  int? googleRecentDays,
}) => QueryPlan(
  original: words,
  words: words,
  rawTags: const [],
  tagTerms: tagTerms,
  tagIds: const [],
  expandedAliases: const [],
  coreTerms: coreTerms,
  contextTerms: contextTerms,
  requiredContext: requiredContext,
  providerQuery: words,
  filter: filter,
  similar: false,
  googleRecentDays: googleRecentDays,
);

http.Response rpc(
  Map<String, dynamic> result, {
  Map<String, String>? headers,
}) => http.Response(
  jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': result}),
  200,
  headers: headers ?? const {},
);

void main() {
  test(
    'reaction suffix is not required verbatim in a community post title',
    () async {
      const html = '''
      {"originalUrl":"https://cdn.example/right.png","title":"보기만 해도 능지 떨어지는","link":"https://gall.dcinside.com/board/view/1"}
      {"originalUrl":"https://cdn.example/wrong.png","title":"카페에서 커피 마시는 짤"}
    ''';
      final collector = NaverImageCollector(
        client: MockClient(
          (_) async => http.Response(
            html,
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      final results = await collector(
        QueryPlanner(MemeCatalog.bundled)
            .plan(const SearchRequest(query: '능지 떨어지는 짤')),
      );
      expect(results.map((a) => a.title), ['보기만 해도 능지 떨어지는']);
    },
  );
  group('SerpApiMcpCollector', () {
    test(
      'detects quota rejection without exposing provider error text',
      () async {
        for (final httpLimit in [true, false]) {
          final client = MockClient((request) async {
            final body = jsonDecode(request.body) as Map;
            return switch (body['method']) {
              'initialize' => rpc({'protocolVersion': '2025-06-18'}),
              'notifications/initialized' => http.Response('', 202),
              _ =>
                httpLimit
                    ? http.Response('', 429)
                    : rpc({
                        'isError': true,
                        'content': [
                          {
                            'type': 'text',
                            'text': 'You have run out of searches. private-debug-data',
                          },
                        ],
                      }),
            };
          });
          await expectLater(
            SerpApiMcpCollector(client: client).call(plan(), 'test'),
            throwsA(
              isA<SerpApiSearchQuotaException>().having(
                (e) => e.message,
                'sanitized message',
                'SerpApi search limit reached',
              ),
            ),
          );
        }
      },
    );

    test(
      'uses the official stateful MCP sequence and GIF parameters',
      () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          switch (body['method']) {
            case 'initialize':
              return rpc(
                {'protocolVersion': '2025-06-18'},
                headers: {'mcp-session-id': 'session-1'},
              );
            case 'notifications/initialized':
              return http.Response('', 202);
            case 'tools/call':
              return rpc({
                'structuredContent': {
                  'result': {
                    'images_results': [
                      {
                        'original': 'https://images.example/approved.gif',
                        'thumbnail': 'https://thumb.example/a.gif',
                        'link': 'https://source.example/a',
                        'title': 'Approved',
                        'format': 'GIF',
                      },
                    ],
                  },
                },
              });
          }
          return http.Response('{}', 400);
        });
        final results = await SerpApiMcpCollector(client: client)
            .call(plan(filter: MediaFilter.gif), 'secret');
        expect(results.single.title, 'Approved');
        expect(results.single.isGif, isTrue);
        expect(requests, hasLength(3));
        expect(requests[0].headers['authorization'], isNull);
        expect(requests[0].headers['mcp-protocol-version'], '2025-06-18');
        expect(requests[1].headers['authorization'], isNull);
        expect(requests[1].headers['mcp-session-id'], 'session-1');
        expect(requests[2].headers['authorization'], 'Bearer secret');
        expect(requests[2].headers['mcp-session-id'], 'session-1');
        final arguments =
            (jsonDecode(requests[2].body) as Map)['params']['arguments'] as Map;
        expect(arguments['mode'], 'complete');
        expect(arguments['params'], containsPair('engine', 'google_images'));
        expect(arguments['params'], containsPair('tbs', 'ift:gif'));
        expect(arguments['params'], containsPair('gl', 'us'));
        expect(arguments['params'], isNot(contains('period_unit')));
      },
    );

    test(
      'uses one Google Images search with a date window and GIF filter',
      () async {
        final searches = <Map>[];
        final client = MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          switch (body['method']) {
            case 'initialize':
              return rpc({'protocolVersion': '2025-06-18'});
            case 'notifications/initialized':
              return http.Response('', 202);
            case 'tools/call':
              searches.add(body['params']['arguments']['params'] as Map);
              return rpc({
                'structuredContent': {
                  'result': {'images_results': []},
                },
              });
            default:
              return http.Response('{}', 400);
          }
        });
        await SerpApiMcpCollector(client: client).call(
          plan(
            words: 'Elon Musk meme',
            filter: MediaFilter.gif,
            googleRecentDays: 30,
          ),
          'secret',
        );
        expect(searches, hasLength(1));
        expect(searches.single, containsPair('period_unit', 'd'));
        expect(searches.single, containsPair('period_value', 30));
        expect(searches.single, containsPair('tbs', 'ift:gif'));
      },
    );

    test('accepts structured string and final valid SSE data', () async {
      var step = 0;
      final client = MockClient((request) async {
        step++;
        if (step == 1) return rpc({'protocolVersion': '2025-06-18'});
        if (step == 2) return http.Response('', 202);
        final first = jsonEncode({
          'jsonrpc': '2.0',
          'result': {
            'structuredContent': {
              'result': jsonEncode({'images_results': []}),
            },
          },
        });
        final finalData = jsonEncode({
          'jsonrpc': '2.0',
          'result': {
            'structuredContent': {
              'result': jsonEncode({
                'images_results': [
                  {'original': 'https://cdn.example/a.png', 'title': 'final'},
                ],
              }),
            },
          },
        });
        return http.Response(
          'data: not-json\n\ndata: $first\n\ndata: $finalData\n',
          200,
        );
      });
      final result = await SerpApiMcpCollector(client: client)
          .call(plan(), 'secret');
      expect(result.single.title, 'final');
    });

    test('rejects protocol, provider and unsafe-original failures', () async {
      Future<void> expectFailure(http.Response Function(int) reply) async {
        var step = 0;
        final client = MockClient((_) async => reply(++step));
        await expectLater(
          SerpApiMcpCollector(client: client).call(plan(), 'secret'),
          throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
        );
      }

      await expectFailure(
        (_) => http.Response('{"jsonrpc":"2.0","error":{"message":"no"}}', 200),
      );
      await expectFailure(
        (step) => step == 1
            ? rpc({'protocolVersion': '2025-06-18'})
            : step == 2
            ? http.Response('', 202)
            : rpc({'isError': true}),
      );
      await expectFailure(
        (step) => step == 1
            ? rpc({'protocolVersion': '2025-06-18'})
            : step == 2
            ? http.Response('', 202)
            : http.Response('not-json', 200),
      );

      var step = 0;
      final client = MockClient((_) async {
        step++;
        if (step == 1) return rpc({'protocolVersion': '2025-06-18'});
        if (step == 2) return http.Response('', 202);
        return rpc({
          'structuredContent': {
            'result': {
              'images_results': [
                {'original': 'http://127.0.0.1/a.gif'},
                {'original': 'https://user:pass@safe.example/a.gif'},
                {'original': 'https://safe.example/good.gif'},
              ],
            },
          },
        });
      });
      final results = await SerpApiMcpCollector(client: client)
          .call(plan(), 'secret');
      expect(results.map((asset) => asset.originalUrl), [
        'https://safe.example/good.gif',
      ]);
    });
  });

  test(
    'Naver keeps neighboring object metadata associated with each original URL',
    () async {
      const html = r'''
      junk {"originalUrl":"https:\/\/cdn.example\/first.gif","link":"https:\/\/source.example\/one","viewerThumb":"https:\/\/thumb.example\/one.jpg","title":"<b>First &amp; Meme</b>","iconInfo":"GIF"}
      {"originalUrl":"https:\/\/cdn.example\/second.png","link":"https:\/\/source.example\/two","viewerThumb":"https:\/\/thumb.example\/two.jpg","title":"Second title","iconInfo":"PNG"}
      {"originalUrl":"http:\/\/127.0.0.1\/blocked.png","title":"Blocked"}
    ''';
      final results = await NaverImageCollector(
        client: MockClient((_) async => http.Response(html, 200)),
      ).call(plan(words: '틀깨기'));
      expect(results, hasLength(2));
      expect(results[0].title, 'First & Meme');
      expect(results[0].originalUrl, 'https://cdn.example/first.gif');
      expect(results[0].previewUrl, 'https://thumb.example/one.jpg');
      expect(results[0].sourceUrl, 'https://source.example/one');
      expect(results[0].isGif, isTrue);
      expect(results[1].title, 'Second title');
      expect(results[1].originalUrl, 'https://cdn.example/second.png');
    },
  );

  test(
    'collector trace is scoped, opaque, and preserves raw provider ranks',
    () async {
      const html = r'''
      {"originalUrl":"https:\/\/cdn.example\/bad.png","title":"wrong"}
      {"originalUrl":"https:\/\/cdn.example\/good.png","title":"approved"}
      {"originalUrl":"https:\/\/cdn.example\/good.png","title":"approved duplicate"}
    ''';
      final events = <CollectorTraceEvent>[];
      final rows = await CollectorTrace.capture(
        () => NaverImageCollector(
          client: MockClient((_) async => http.Response(html, 200)),
        ).call(plan(coreTerms: ['approved'])),
        onEvent: events.add,
      );

      expect(rows.single.originalProviderRank, 2);
      final returned = events.singleWhere(
        (event) => event.outcome == 'returned',
      );
      expect(returned.rawRank, 2);
      expect(returned.candidateId, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(returned.candidateId, isNot(contains('cdn.example')));
      expect(
        events.where((event) => event.outcome == 'concept-miss').single.rawRank,
        1,
      );
      expect(
        events.where((event) => event.outcome == 'duplicate').single.rawRank,
        3,
      );

      final outside = <CollectorTraceEvent>[];
      CollectorTrace.emit(
        const CollectorTraceEvent(
          engine: 'naver',
          rawRank: 1,
          pass: 1,
          outcome: 'outside',
        ),
      );
      expect(outside, isEmpty);
    },
  );

  test(
    'Naver challenge documents are provider failures, not empty results',
    () async {
      final events = <CollectorTraceEvent>[];
      await expectLater(
        CollectorTrace.capture(
          () => NaverImageCollector(
            client: MockClient(
              (_) async => http.Response(
                '<html>비정상적인 접근이 감지되었습니다</html>',
                200,
                headers: const {'content-type': 'text/html; charset=utf-8'},
              ),
            ),
          ).call(plan()),
          onEvent: events.add,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'sanitized failure',
            'Naver image search failed',
          ),
        ),
      );
      expect(events.single.outcome, 'challenge');
    },
  );

  test(
    'a hidden duplicate survives collection to veto its public twin',
    () async {
      const html = r'''
      {"originalUrl":"https:\/\/cdn.example\/same.gif","title":"approved"}
      {"originalUrl":"https:\/\/cdn.example\/same.gif","link":"https:\/\/ilbe.com\/post","title":"unrelated"}
    ''';
      final events = <CollectorTraceEvent>[];
      final search = plan(coreTerms: ['approved']);
      final rows = await CollectorTrace.capture(
        () => NaverImageCollector(
          client: MockClient((_) async => http.Response(html, 200)),
        ).call(search),
        onEvent: events.add,
      );
      expect(rows, hasLength(2));
      expect(events.any((event) => event.outcome == 'hidden-source'), isTrue);
      expect(const RankingService().mergeAndRank([rows], search), isEmpty);
    },
  );

  test('Naver records the raw rank of an exact-result overflow', () async {
    final html = StringBuffer();
    for (var index = 1; index <= 33; index++) {
      html.write(
        '{"originalUrl":"https://cdn.example/$index.png","title":"approved $index"}',
      );
    }
    final events = <CollectorTraceEvent>[];
    final rows = await CollectorTrace.capture(
      () => NaverImageCollector(
        client: MockClient((_) async => http.Response(html.toString(), 200)),
      ).call(plan(coreTerms: ['approved'])),
      onEvent: events.add,
    );
    expect(rows, hasLength(32));
    final overflow = events.singleWhere(
      (event) => event.outcome == 'cap' && event.rawRank == 33,
    );
    expect(overflow.candidateId, matches(RegExp(r'^[a-f0-9]{64}$')));
  });

  test(
    'Naver applies required context, core, and tag concept filters',
    () async {
      const html = r'''
      {"originalUrl":"https:\/\/cdn.example\/approved-stamp.gif","title":"Approved stamp","iconInfo":"GIF"}
      {"originalUrl":"https:\/\/cdn.example\/knuckles-approved.gif","title":"Knuckles approved","iconInfo":"GIF"}
      {"originalUrl":"https:\/\/cdn.example\/knuckles-tagless.gif","title":"Knuckles approved","link":"https:\/\/source.example\/plain","iconInfo":"GIF"}
      {"originalUrl":"https:\/\/cdn.example\/knuckles-tagged.gif","title":"Knuckles approved","link":"https:\/\/source.example\/sonic","iconInfo":"GIF"}
    ''';
      final collector = NaverImageCollector(
        client: MockClient((_) async => http.Response(html, 200)),
      );
      final required = await collector.call(
        plan(coreTerms: ['approved'], requiredContext: ['knuckles']),
      );
      expect(
        required.map((asset) => asset.title),
        everyElement(contains('Knuckles')),
      );

      final tagged = await collector.call(
        plan(
          coreTerms: ['approved'],
          requiredContext: ['knuckles'],
          tagTerms: ['sonic'],
        ),
      );
      expect(tagged, hasLength(1));
      expect(tagged.single.originalUrl, contains('tagged'));
    },
  );

  test('unknown Korean dialogue retries empty Naver searches verbatim', () {
    const planner = QueryPlanner(MemeCatalog.bundled);
    for (final phrase in ['지금이야 어서타', '늦었어 얼른 가', '차들어 커피야', '이게 나라야']) {
      final search = planner.plan(SearchRequest(query: phrase));
      expect(search.providerQuery, phrase);
      expect(search.naverQuery, '$phrase 짤');
      expect(
        planner.retryDialogue(search, naverHadNoMatches: true)?.naverQuery,
        phrase,
      );
    }
    final topic = planner.plan(const SearchRequest(query: '이재용 인터뷰'));
    expect(topic.providerQuery, '이재용 인터뷰 밈');
    expect(topic.naverQuery, '이재용 인터뷰 짤');
  });

  test(
    'Naver accepts a punctuated quote and rejects unrelated images',
    () async {
      const planner = QueryPlanner(MemeCatalog.bundled);
      final collector = NaverImageCollector(
        client: MockClient((request) async {
          expect(request.url.queryParameters['query'], '차들어 커피야');
          return http.Response(
            '''
          {"originalUrl":"https://images.example/scene.png","title":"차 들어, 커피야."}
          {"originalUrl":"https://images.example/coffee.png","title":"차와 커피의 카페인 차이"}
          {"originalUrl":"https://images.example/label.png","title":"커피야 맛있지"}
          ''',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      final plan = planner.plan(const SearchRequest(query: '차들어 커피야'));
      final results = await collector(
        planner.retryDialogue(plan, naverHadNoMatches: true)!,
      );
      expect(results.map((result) => result.title), ['차 들어, 커피야.']);
    },
  );

  test('Naver recovers related dialogue when no exact title matches', () async {
    const planner = QueryPlanner(MemeCatalog.bundled);
    final collector = NaverImageCollector(
      client: MockClient(
        (_) async => http.Response(
          '''
        {"originalUrl":"https://images.example/long.png","title":"지금이야, 설명할 시간이 없어 어서 타!"}
        {"originalUrl":"https://images.example/meme.png","title":"설명할 시간이 없어 어서 타 짤 모음"}
        {"originalUrl":"https://images.example/travel.png","title":"기차에 어서 타세요"}
        {"originalUrl":"https://images.example/vague.png","title":"지금이야 짤 모음"}
        {"originalUrl":"https://images.example/other.png","title":"시간이 없으니 얼른 가 밈"}
      ''',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    for (final query in ['지금이야 어서타', '지금이야 어서 타']) {
      final rows = await collector.call(
        planner.plan(SearchRequest(query: query)),
      );
      expect(rows.map((row) => row.originalUrl), [
        'https://images.example/long.png',
        'https://images.example/meme.png',
      ]);
    }
    final tagged = await collector.call(
      planner.plan(const SearchRequest(query: '지금이야 어서타', tags: ['헬다이버즈'])),
    );
    expect(tagged, isEmpty);
    final different = await collector.call(
      planner.plan(const SearchRequest(query: '늦었어 얼른 가')),
    );
    expect(different.single.originalUrl, 'https://images.example/other.png');
  });

  test('Naver keeps exact matches ahead of dialogue recovery', () async {
    final search = const QueryPlanner(MemeCatalog.bundled)
        .plan(const SearchRequest(query: '지금이야 어서타'));
    final rows = await NaverImageCollector(
      client: MockClient(
        (_) async => http.Response(
          '''
        {"originalUrl":"https://images.example/meme.png","title":"설명할 시간이 없어 어서 타 짤"}
        {"originalUrl":"https://images.example/exact.png","title":"지금이야! 어서 타!"}
      ''',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    ).call(search);
    expect(rows.single.originalUrl, 'https://images.example/exact.png');
  });

  test(
    'Naver preserves a source-scene variant beside an exact fan caption',
    () async {
      final planner = QueryPlanner(MemeCatalog.bundled);
      final requested = <String>[];
      final collector = NaverImageCollector(
        client: MockClient((request) async {
          requested.add(request.url.queryParameters['query']!);
          return http.Response(
            '''
        {"originalUrl":"https://images.example/fan.png","title":"내가 먼저 기다리고 있었어 팬아트"}
        {"originalUrl":"https://images.example/real.png","title":"장면 캡처 내가 먼저 너를 기다리고 있었어"}
        {"originalUrl":"https://images.example/other.png","title":"장면 캡처 잠시 전까지 있었어"}
        ''',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      final plan = planner.plan(const SearchRequest(query: '내가 먼저 기다리고 있었어'));
      final rows = await collector(plan);
      expect(rows.map((row) => row.originalUrl), [
        'https://images.example/fan.png',
        'https://images.example/real.png',
      ]);
      expect(requested, [plan.naverQuery]);
    },
  );
}
