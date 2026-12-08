import 'dart:io';
import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/core/device_app_services.dart';
import 'package:meme_searcher/core/device_google_images.dart';
import 'package:meme_searcher/core/local_library_store.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/query_plan.dart';
import 'package:meme_searcher/core/serpapi_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LocalLibraryStore store;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('google-route-');
    store = await LocalLibraryStore.open(directory: root);
  });
  tearDown(() => root.delete(recursive: true));

  DeviceAppServices app(
    FutureOr<DeviceGoogleResult> Function(QueryPlan) direct, {
    Future<List<MemeAsset>> Function(QueryPlan, String)? paid,
    int remaining = 4,
    Future<List<MemeAsset>> Function(QueryPlan)? naver,
  }) => DeviceAppServices(
    store: store,
    directGoogleSearch: (plan) async => direct(plan),
    googleSearch: paid,
    fetchQuota: (_) async => SerpApiQuota(totalRemaining: remaining),
    naverSearch: naver ?? (_) async => const [],
  );

  test(
    'direct results work without a key and filtered or empty pages never pay',
    () async {
      var paid = 0;
      final result = await app(
        (_) => const DeviceGoogleResult(DeviceGoogleStatus.results, [
          MemeAsset(
            id: 'direct',
            title: 'gru plan',
            origin: 'web',
            engines: ['google'],
          ),
        ]),
        paid: (_, _) async {
          paid++;
          return const [];
        },
      ).search(const SearchRequest(query: 'gru plan', scope: SearchScope.web));
      expect(result.assets.map((x) => x.id), contains('direct'));
      expect(paid, 0);
    },
  );

  test(
    'progress shows Naver while Google is still pending, then merges it',
    () async {
      final google = Completer<DeviceGoogleResult>();
      final naver = Completer<List<MemeAsset>>();
      final service = app((_) => google.future, naver: (_) => naver.future);
      final first = Completer<SearchResponse>();
      final snapshots = <SearchResponse>[];
      final finished = service
          .searchProgressively(
            const SearchRequest(
              query: 'community reaction',
              scope: SearchScope.web,
            ),
          )
          .forEach((snapshot) {
            snapshots.add(snapshot);
            if (!first.isCompleted) first.complete(snapshot);
          });
      naver.complete(const [
        MemeAsset(
          id: 'naver-fast',
          title: 'community reaction 짤',
          origin: 'web',
          format: 'PNG',
          originalUrl: 'https://example.test/naver.png',
          engines: ['naver'],
        ),
      ]);
      final early = await first.future.timeout(const Duration(seconds: 2));
      expect(google.isCompleted, isFalse);
      expect(early.assets.single.id, 'naver-fast');
      expect(early.assets.single.submittedQuery, 'community reaction');
      google.complete(
        const DeviceGoogleResult(DeviceGoogleStatus.results, [
          MemeAsset(
            id: 'google-late',
            title: 'community reaction',
            origin: 'web',
            format: 'PNG',
            originalUrl: 'https://example.test/google.png',
            engines: ['google'],
          ),
        ]),
      );
      await finished;
      expect(
        snapshots.last.assets.map((a) => a.id),
        containsAll(['naver-fast', 'google-late']),
      );
    },
  );

  test(
    'unreadable falls back once when key exists; library-only never routes',
    () async {
      FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': 'k'});
      var direct = 0, paid = 0;
      final service = app(
        (_) {
          direct++;
          return const DeviceGoogleResult(DeviceGoogleStatus.unreadable);
        },
        paid: (_, _) async {
          paid++;
          return const [];
        },
      );
      await service.search(
        const SearchRequest(query: 'gru', scope: SearchScope.web),
      );
      expect(direct, 1);
      expect(paid, 1);
      await service.search(
        const SearchRequest(query: 'gru', scope: SearchScope.library),
      );
      expect(direct, 1);
      expect(paid, 1);
    },
  );

  test('identical concurrent direct searches share one collection and retain naver', () async {
    var direct = 0, naver = 0;
    final service = app(
      (_) async {
        direct++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return const DeviceGoogleResult(DeviceGoogleStatus.empty);
      },
      naver: (_) async {
        naver++;
        return const [
          MemeAsset(
            id: 'naver',
            title: 'gru',
            origin: 'web',
            engines: ['naver'],
          ),
        ];
      },
    );
    final pair = await Future.wait([
      service.search(const SearchRequest(query: 'gru')),
      service.search(const SearchRequest(query: 'gru')),
    ]);
    expect(direct, 1);
    expect(naver, 1);
    expect(pair.first.assets.map((x) => x.id), contains('naver'));
  });

  test(
    'explicit zero and local filtering both preserve paid quota with a key',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'serpapi_api_key': 'test-key',
      });
      for (final page in [
        const DeviceGoogleResult(DeviceGoogleStatus.empty),
        const DeviceGoogleResult(DeviceGoogleStatus.results, [
          MemeAsset(
            id: 'off-topic',
            title: 'unrelated',
            origin: 'web',
            engines: ['google'],
            originalUrl: 'https://images.example/unrelated.png',
          ),
        ]),
      ]) {
        var paid = 0;
        final response =
            await app(
              (_) => page,
              paid: (_, _) async {
                paid++;
                return [];
              },
            ).search(
              const SearchRequest(
                query: 'reaction',
                tags: ['specific-never-matches'],
                scope: SearchScope.web,
              ),
            );
        expect(response.assets, isEmpty);
        expect(response.error, isNull);
        expect(paid, 0);
      }
    },
  );

  test('challenge uses only one paid search and zero balance keeps local and Naver', () async {
    FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': 'test-key'});
    const query = 'reaction';
    await store.upsertAll([
      const MemeAsset(id: 'saved', title: query, origin: 'library'),
    ]);
    for (final remaining in [0, 1]) {
      var paid = 0;
      final service = app(
        (_) => const DeviceGoogleResult(DeviceGoogleStatus.captcha),
        remaining: remaining,
        paid: (_, _) async {
          paid++;
          return [];
        },
        naver: (_) async => const [
          MemeAsset(
            id: 'naver-control',
            title: 'reaction from Naver',
            origin: 'web',
            engines: ['naver'],
            originalUrl: 'https://images.example/naver.png',
          ),
        ],
      );
      final response = await service.search(const SearchRequest(query: query));
      expect(
        response.assets.map((a) => a.id),
        containsAll(['saved', 'naver-control']),
      );
      expect(paid, remaining);
      if (remaining == 0) {
        expect(
          response.attempts.firstWhere((a) => a.engine == 'google').failure,
          SearchFailure.quotaExceeded,
        );
      }
    }
  });
}
