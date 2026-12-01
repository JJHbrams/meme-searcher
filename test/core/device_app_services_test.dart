import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/core/catalog.dart';
import 'package:meme_searcher/core/device_app_services.dart';
import 'package:meme_searcher/core/local_library_store.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/query_plan.dart';
import 'package:meme_searcher/core/search_trace.dart';
import 'package:meme_searcher/core/serpapi_account.dart';
import 'package:meme_searcher/core/web_collectors.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temporaryRoot;
  late LocalLibraryStore store;
  late DeviceAppServices services;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    temporaryRoot = await Directory.systemTemp.createTemp(
      'meme-searcher-test-',
    );
    store = await LocalLibraryStore.open(directory: temporaryRoot);
    services = DeviceAppServices(store: store);
    await services.initialize();
  });

  tearDown(() async {
    if (await temporaryRoot.exists()) {
      await temporaryRoot.delete(recursive: true);
    }
  });

  test('initializes bundled library and keeps local query behavior', () async {
    for (final seed in MemeCatalog.seedAssets) {
      expect(
        sha256.convert(await File(seed.file).readAsBytes()).toString(),
        seed.sha256,
      );
    }
    expect(await services.library(), hasLength(5));
    expect(await services.library(filter: MediaFilter.gif), hasLength(2));

    final coming = await services.search(
      const SearchRequest(
        query: '좋다 지금 간다 기다려라',
        scope: SearchScope.library,
        tags: ['헬다2'],
      ),
    );
    expect(
      coming.assets.map((asset) => asset.id),
      contains('helldivers-coming'),
    );

    final unknown = await services.search(
      const SearchRequest(
        query: 'no-such-meme-keyword',
        scope: SearchScope.library,
        tags: ['not-a-real-tag'],
      ),
    );
    expect(unknown.assets, isEmpty);

    final withoutSimilar = await services.search(
      const SearchRequest(query: '내가 간다 기다려라', scope: SearchScope.library),
    );
    final withSimilar = await services.search(
      const SearchRequest(
        query: '내가 간다 기다려라',
        scope: SearchScope.library,
        similar: true,
      ),
    );
    expect(withoutSimilar.assets, isEmpty);
    expect(withSimilar.assets, isNotEmpty);
  });

  test('deleted bundled samples stay removed after initialization', () async {
    final sample = (await services.library()).first;
    final media = await services.loadMedia(sample);
    expect(await services.deleteLocalAssets([sample.id]), 1);
    expect(
      (await services.library()).map((asset) => asset.id),
      isNot(contains(sample.id)),
    );

    final reopened = DeviceAppServices(
      store: await LocalLibraryStore.open(directory: temporaryRoot),
    );
    await reopened.initialize();
    expect(
      (await reopened.library()).map((asset) => asset.id),
      isNot(contains(sample.id)),
    );

    // Saving bytes again is an explicit user action and remains allowed.
    final saved = await reopened.saveToLibrary(media);
    expect(
      (await reopened.library()).map((asset) => asset.id),
      contains(saved.id),
    );
  });

  test(
    'zero results retry just the dialogue, keeping scope, tags and format',
    () async {
      FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': 'test'});
      final google = <QueryPlan>[];
      final naver = <QueryPlan>[];
      final app = DeviceAppServices(
        store: store,
        googleSearch: (plan, _) async {
          google.add(plan);
          return const [];
        },
        naverSearch: (plan) async {
          naver.add(plan);
          return plan.relaxedDialogue
              ? const [
                  MemeAsset(
                    id: 'related',
                    title: '어서 타 짤 자동차 패러디',
                    origin: 'web',
                    format: 'PNG',
                  ),
                  MemeAsset(
                    id: 'no-tag',
                    title: '어서 타 짤 자동차',
                    origin: 'web',
                    format: 'PNG',
                  ),
                  MemeAsset(
                    id: 'wrong-type',
                    title: '어서 타 짤 자동차 패러디',
                    origin: 'web',
                    format: 'GIF',
                  ),
                  MemeAsset(
                    id: 'wrong-quote',
                    title: '자동차 패러디 짤',
                    origin: 'web',
                    format: 'PNG',
                  ),
                ]
              : const [
                  MemeAsset(
                    id: 'naver-initial-gif',
                    title: '지금이야 어서타 자동차 패러디',
                    origin: 'web',
                    format: 'GIF',
                  ),
                ];
        },
      );
      const request = SearchRequest(
        query: '지금이야 어서타',
        scope: SearchScope.web,
        filter: MediaFilter.staticImage,
        tags: ['자동차', '패러디'],
      );
      final result = await app.search(request);
      expect(result.assets.map((item) => item.id), ['related']);
      expect(result.assets.single.submittedQuery, request.fullQuery);
      expect(result.message, contains('대사 일부'));
      expect(
        result.attempts.map((attempt) => attempt.engine),
        isNot(contains('library')),
      );
      expect(google.map((plan) => plan.relaxedDialogue), [false]);
      expect(naver.map((plan) => plan.relaxedDialogue), [false, true]);
      expect(naver.last.naverQuery, '어서타 짤 자동차 패러디');
      expect(google.last.filter, MediaFilter.staticImage);

      expect((await app.search(request)).assets.single.id, 'related');
      expect(google, hasLength(1));
      expect(naver, hasLength(2));
    },
  );

  test(
    'web search reports initial quota or provider failure after an empty retry',
    () async {
      FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': 'test'});
      for (final quota in [true, false]) {
        var google = 0;
        var naver = 0;
        final app = DeviceAppServices(
          store: store,
          googleSearch: (plan, _) async {
            google++;
            if (quota) throw SerpApiSearchQuotaException();
            throw StateError('provider failed');
          },
          naverSearch: (_) async {
            naver++;
            return const [];
          },
        );
        final result = await app.search(
          const SearchRequest(query: '지금이야 어서타', scope: SearchScope.web),
        );
        expect(result.assets, isEmpty);
        expect(
          result.error,
          contains(quota ? 'SerpApi 검색 한도' : 'Google 이미지 검색에 실패'),
        );
        expect(result.error, contains('네이버에서는 조건에 맞는 짤이 없어요.'));
        expect(result.message, isNull);
        expect(google, 1);
        expect(naver, 2);
      }
    },
  );

  test(
    'Naver dialogue results stay visible when Google is over quota',
    () async {
      FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': 'test'});
      final naverQueries = <String>[];
      final app = DeviceAppServices(
        store: store,
        googleSearch: (_, _) async => throw SerpApiSearchQuotaException(),
        naverSearch: (plan) async {
          naverQueries.add(plan.naverQuery);
          if (plan.naverQuery.endsWith(' 짤')) return const [];
          return const [
            MemeAsset(
              id: 'naver-scene',
              title: '차 들어, 커피야.',
              origin: 'web',
              originalUrl: 'https://images.example/scene.png',
              formatHint: 'PNG',
              engines: ['naver'],
            ),
          ];
        },
      );
      final result = await app.search(const SearchRequest(query: '차들어 커피야'));
      expect(naverQueries, ['차들어 커피야 짤', '차들어 커피야']);
      expect(result.assets.single.id, 'naver-scene');
      expect(result.error, isNull);
      expect(result.message, contains('자동으로 붙인 검색어'));
    },
  );

  test(
    'a completed web search shows a no-match message after one retry',
    () async {
      FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': 'test'});
      final app = DeviceAppServices(
        store: store,
        googleSearch: (_, _) async => const [],
        naverSearch: (_) async => const [],
      );
      final result = await app.search(
        const SearchRequest(
          query: '"There is nothing left here"',
          scope: SearchScope.web,
        ),
      );
      expect(result.assets, isEmpty);
      expect(result.error, isNull);
      expect(result.message, '검색 조건에 맞는 짤이 없어요.');
      expect(result.attempts, hasLength(3));
      expect(
        result.attempts.map((attempt) => attempt.query),
        contains('left here meme'),
      );
    },
  );

  test('drawer retry stays local and a strict match skips recovery', () async {
    await store.upsertAll(const [
      MemeAsset(
        id: 'drawer-dialogue',
        title: '어서 타',
        origin: 'library',
        format: 'GIF',
        tags: [MemeTag(id: 'car', label: '자동차')],
      ),
    ]);
    final app = DeviceAppServices(
      store: store,
      googleSearch: (_, _) async => fail('Drawer scope cannot call Google'),
      naverSearch: (_) async => fail('Drawer scope cannot call Naver'),
    );
    final expanded = await app.search(
      const SearchRequest(
        query: '지금이야 어서타',
        scope: SearchScope.library,
        filter: MediaFilter.gif,
        tags: ['자동차'],
      ),
    );
    expect(expanded.assets.single.id, 'drawer-dialogue');
    expect(expanded.attempts.map((attempt) => attempt.engine), [
      'library',
      'library',
    ]);

    final exact = await app.search(
      const SearchRequest(
        query: '어서 타',
        scope: SearchScope.library,
        filter: MediaFilter.gif,
      ),
    );
    expect(exact.assets.single.id, 'drawer-dialogue');
    expect(exact.attempts, hasLength(1));
    expect(exact.message, isNull);
  });

  test('account quota follows the currently configured key', () async {
    const sample = SerpApiQuota(monthlyRemaining: 14, monthlyLimit: 20);
    final requests = <String>[];
    final app = DeviceAppServices(
      store: store,
      verifyKey: (_) async {},
      fetchQuota: (key) async {
        requests.add(key);
        return sample;
      },
    );
    // The synthetic stored value also masks any developer environment key.
    FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': ''});
    expect(await app.readSerpApiQuota(), isNull);
    expect(requests, isEmpty);
    await app.writeSerpApiKey('test-one');
    expect(await app.readSerpApiQuota(), same(sample));
    await app.writeSerpApiKey('test-two');
    expect(await app.readSerpApiQuota(), same(sample));
    expect(requests, ['test-one', 'test-two']);
  });

  test(
    'setup persists deferral and keeps the old key on failed verification',
    () async {
      final setup = DeviceAppServices(
        store: store,
        verifyKey: (key) async {
          if (key != 'test-valid') throw StateError('Rejected synthetic key');
        },
      );
      expect((await setup.settings()).serpApiSetupDeferred, isFalse);
      await setup.deferSerpApiSetup();
      await setup.writeSerpApiKey(' test-valid ');
      await expectLater(
        setup.writeSerpApiKey('test-invalid'),
        throwsStateError,
      );
      final restarted = DeviceAppServices(store: store);
      expect(await restarted.readSerpApiKey(), 'test-valid');
      final settings = await restarted.settings();
      expect(settings.serpApiKeySource, 'app');
      expect(settings.serpApiSetupDeferred, isTrue);
    },
  );

  test(
    'favorites survive a new store instance and saved GIF keeps bytes',
    () async {
      final approved = (await services.library(filter: MediaFilter.gif)).first;
      await services.toggleFavorite(approved.id);
      final reopened = DeviceAppServices(
        store: await LocalLibraryStore.open(directory: temporaryRoot),
      );
      await reopened.initialize();
      expect(
        (await reopened.library(favoritesOnly: true)).map((asset) => asset.id),
        contains(approved.id),
      );

      final media = await reopened.loadMedia(approved);
      final saved = await reopened.saveToLibrary(media);
      expect(
        await File(saved.filePath!).readAsBytes(),
        orderedEquals(media.bytes),
      );
    },
  );

  test('keeps web Home state durable without adding it to local library', () async {
    const web = MemeAsset(
      id: 'web-favorite',
      title: 'Remote favorite',
      origin: 'web',
      originalUrl: 'https://example.test/original.jpg',
      previewUrl: 'https://example.test/preview.jpg',
    );
    final home = DeviceAppServices(
      store: store,
      naverSearch: (_) async => [web],
    );
    await home.initialize();
    await home.markRecent(web.id, asset: web);
    final favorited = await home.toggleFavorite(web.id, asset: web);
    expect(favorited.favorite, isTrue);
    expect(
      (await home.library()).map((asset) => asset.id),
      isNot(contains(web.id)),
    );
    expect(
      (await home.library(recentOnly: true)).single.previewUrl,
      web.previewUrl,
    );
    expect(
      (await home.library(favoritesOnly: true)).map((asset) => asset.id),
      contains(web.id),
    );

    final repeat = await home.search(
      const SearchRequest(query: 'remote', scope: SearchScope.web),
    );
    expect(repeat.assets.single.favorite, isTrue);

    final reopened = DeviceAppServices(
      store: await LocalLibraryStore.open(directory: temporaryRoot),
    );
    expect(
      (await reopened.library(recentOnly: true)).single.originalUrl,
      web.originalUrl,
    );
    expect(
      (await reopened.library(favoritesOnly: true)).single.favorite,
      isTrue,
    );
    await reopened.toggleFavorite(web.id);
    // A stale card snapshot must not re-bookmark an item the user just removed.
    await reopened.markRecent(web.id, asset: favorited);
    expect((await reopened.library(recentOnly: true)).single.favorite, isFalse);
    expect(await reopened.library(favoritesOnly: true), isEmpty);
  });

  test('persists ordered, deduplicated and limited search history', () async {
    for (final query in [
      'one',
      'two',
      ' ONE ',
      'three',
      'four',
      'five',
      'six',
    ]) {
      await services.recordSearch(query);
    }
    expect(
      await services.recentSearches(),
      orderedEquals(['six', 'five', 'four', 'three', 'ONE']),
    );
    final reopened = DeviceAppServices(
      store: await LocalLibraryStore.open(directory: temporaryRoot),
    );
    expect(
      await reopened.recentSearches(),
      orderedEquals(['six', 'five', 'four', 'three', 'ONE']),
    );
  });

  test('new web search snapshots retain a cached recent original', () async {
    const initial = MemeAsset(
      id: 'cached-web',
      title: 'Cached web',
      origin: 'web',
      originalUrl: 'https://example.test/original.jpg',
      previewUrl: 'https://example.test/preview.jpg',
    );
    const inspectedOriginal = MemeAsset(
      id: 'cached-web',
      title: 'Cached web',
      origin: 'web',
      originalUrl: 'https://example.test/original.jpg',
      previewUrl: 'https://example.test/preview.jpg',
      filePath: '/cached/original.jpg',
      format: 'JPEG',
      verified: true,
      inspectionStatus: 'static',
    );
    await store.recent(initial.id, asset: initial);
    await store.refreshRecentAsset(inspectedOriginal);
    // A repeated search result contains links but not inspection/cache fields.
    await store.recent(initial.id, asset: initial);

    final cached = store.recentAssets().single;
    expect(cached.filePath, inspectedOriginal.filePath);
    expect(cached.format, 'JPEG');
    expect(cached.previewUrl, initial.previewUrl);
  });

  test('opens legacy local indexes without new Home fields', () async {
    final legacyRoot = await Directory.systemTemp.createTemp('meme-legacy-');
    addTearDown(() => legacyRoot.delete(recursive: true));
    final index = File(
      '${legacyRoot.path}${Platform.pathSeparator}meme_drawer${Platform.pathSeparator}library.json',
    );
    await index.parent.create(recursive: true);
    await index.writeAsString(
      jsonEncode({
        'version': 1,
        'assets': [
          const MemeAsset(
            id: 'legacy',
            title: 'Legacy',
            origin: 'library',
          ).toJson(),
        ],
        'recent': ['legacy'],
      }),
    );
    final legacy = DeviceAppServices(
      store: await LocalLibraryStore.open(directory: legacyRoot),
    );
    expect((await legacy.library(recentOnly: true)).map((asset) => asset.id), [
      'legacy',
    ]);
    expect(await legacy.recentSearches(), isEmpty);
  });

  test('a search with tracing disabled records nothing', () async {
    await services.search(
      const SearchRequest(
        query: '좋다 지금 간다 기다려라',
        scope: SearchScope.library,
        trace: false,
        tags: ['헬다2'],
      ),
    );
    expect(await services.recentSearchTraces(), isEmpty);
  });

  test('an opt-in traced search records candidate lineage locally', () async {
    final response = await services.search(
      const SearchRequest(
        query: '좋다 지금 간다 기다려라',
        scope: SearchScope.library,
        tags: ['헬다2'],
        trace: true,
      ),
    );
    expect(response.assets, isNotEmpty);
    final traces = await services.recentSearchTraces();
    expect(traces, hasLength(1));
    final trace = traces.single;
    expect(trace.query, isNotEmpty);
    expect(trace.attempts, isNotEmpty);
    expect(
      trace.events.where((e) => e.stage == CandidateTraceStage.ranked),
      isNotEmpty,
    );
    expect(trace.rankedCandidates, isNotEmpty);
  });

  final shouldRunLive =
      Platform.environment['MEME_SEARCHER_LIVE_TEST'] == '1' &&
      (Platform.environment['SERPAPI_API_KEY'] ?? '').isNotEmpty;
  test(
    'live SerpApi GIF search returns an inspected moving original',
    () async {
      final previousOverrides = HttpOverrides.current;
      Object? collectorFailure;
      // Flutter's test binding installs a 400-only HttpOverride. It is removed
      // only for this explicit live test; normal TLS validation remains intact.
      HttpOverrides.global = null;
      try {
        final liveServices = DeviceAppServices(
          store: store,
          googleSearch: (QueryPlan plan, String key) async {
            try {
              return await SerpApiMcpCollector().call(plan, key);
            } catch (error) {
              collectorFailure = error;
              rethrow;
            }
          },
        );
        final response = await liveServices.search(
          const SearchRequest(
            query: 'approved!',
            scope: SearchScope.web,
            filter: MediaFilter.gif,
          ),
        );
        final google = response.attempts.firstWhere(
          (attempt) => attempt.engine == 'google',
        );
        final naver = response.attempts.firstWhere(
          (attempt) => attempt.engine == 'naver',
        );
        final gifAssets = response.assets.where(
          (asset) => asset.isGif && asset.originalUrl != null,
        );
        // Deliberately operational-only output: neither key nor URL is printed.
        // ignore: avoid_print
        print(
          'live google=${google.status}/${google.count} naver=${naver.status}/${naver.count} '
          'results=${response.assets.length} collector=${collectorFailure?.runtimeType ?? 'none'}/${_safeErrorCode(collectorFailure)}',
        );
        expect(google.status, 'ok');
        expect(gifAssets, isNotEmpty);

        MediaFile? moving;
        for (final asset in gifAssets.take(12)) {
          try {
            final media = await liveServices.loadMedia(asset);
            if (media.asset.motionVerified) {
              moving = media;
              break;
            }
          } catch (_) {
            // A candidate can disappear after search; continue to another result.
          }
        }
        expect(moving, isNotNull);
        // ignore: avoid_print
        print(
          'live gifFrames=${moving!.asset.frames} sha256=${sha256.convert(moving.bytes)}',
        );
        expect(moving.asset.frames, greaterThan(1));
        expect(moving.asset.motionVerified, isTrue);
      } finally {
        HttpOverrides.global = previousOverrides;
      }
    },
    skip: shouldRunLive
        ? false
        : 'Set MEME_SEARCHER_LIVE_TEST=1 with SERPAPI_API_KEY.',
  );
}

String _safeErrorCode(Object? error) {
  if (error is SocketException) return 'socket';
  if (error is HttpException) return 'http';
  if (error == null) return 'none';
  return 'collector-error';
}
