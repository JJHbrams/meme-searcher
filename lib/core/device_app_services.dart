// ignore_for_file: curly_braces_in_flow_control_structures, prefer_initializing_formals, unnecessary_non_null_assertion

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'app_services.dart';
import 'catalog.dart';
import 'local_library_store.dart';
import 'meme_feedback_store.dart';
import 'meme_source_policy.dart';
import 'models.dart';
import 'query_plan.dart';
import 'ranking_service.dart';
import 'media_inspector.dart';
import 'safe_media_downloader.dart';
import 'search_trace.dart';
import 'collector_trace.dart';
import 'serpapi_account.dart';
import 'web_collectors.dart';
import 'device_google_images.dart';
import 'visual_matcher.dart';

/// Device-local implementation. Web collectors deliberately remain injectable:
/// this keeps the user-owned API key out of UI code and makes partial failures
/// independent from the local library.
class DeviceAppServices implements AppServices, ProgressiveSearchServices {
  DeviceAppServices({
    this.catalog = MemeCatalog.bundled,
    AssetBundle? bundle,
    FlutterSecureStorage? secureStorage,
    LocalLibraryStore? store,
    SafeMediaDownloader? downloader,
    Future<void> Function(String)? verifyKey,
    Future<SerpApiQuota> Function(String)? fetchQuota,
    Future<List<MemeAsset>> Function(QueryPlan, String)? googleSearch,
    Future<DeviceGoogleResult> Function(QueryPlan)? directGoogleSearch,
    Future<List<MemeAsset>> Function(QueryPlan)? naverSearch,
  }) : _bundle = bundle ?? rootBundle,
       _secureStorage = secureStorage ?? const FlutterSecureStorage(),
       _verifyKey = verifyKey ?? verifySerpApiKey,
       _fetchQuota = fetchQuota ?? fetchSerpApiQuota,
       _store = store,
       _downloader = downloader ?? SafeMediaDownloader(),
       _googleSearch = googleSearch ?? SerpApiMcpCollector().call,
       _directGoogleSearch =
           directGoogleSearch ??
           (googleSearch == null && (Platform.isWindows || Platform.isAndroid)
               ? const DeviceGoogleImagesCollector().call
               : null),
       _naverSearch = naverSearch ?? NaverImageCollector().call;

  final MemeCatalog catalog;
  final AssetBundle _bundle;
  final FlutterSecureStorage _secureStorage;
  final Future<void> Function(String) _verifyKey;
  final Future<SerpApiQuota> Function(String) _fetchQuota;
  LocalLibraryStore? _store;
  late final MemeFeedbackStore _feedback;
  SearchTraceStore? _traceStore;
  final Future<List<MemeAsset>> Function(QueryPlan, String)? _googleSearch;
  final Future<DeviceGoogleResult> Function(QueryPlan)? _directGoogleSearch;
  final Future<List<MemeAsset>> Function(QueryPlan)? _naverSearch;
  final RankingService _ranking = const RankingService();
  final SafeMediaDownloader _downloader;
  final Map<String, Future<String?>> _formatProbes = {};
  final Map<String, Future<_ProbedAsset?>> _visualProbes = {};
  final List<Future<void>> _formatProbeSlots = List.filled(
    3,
    Future<void>.value(),
  );
  int _nextFormatSlot = 0;
  final Map<String, _CachedSearch> _cache = {};
  final Map<String, Future<_CachedSearch>> _inFlightWeb = {};
  ({String key, DateTime at, SerpApiQuota value})? _recentQuota;
  VisualMatcher? _visualMatcher;
  bool _initialized = false;
  Future<void>? _initializing;

  @override
  Future<void> initialize() {
    if (_initialized) return Future.value();
    final pending = _initializing;
    if (pending != null) return pending;
    final initialization = _initialize();
    _initializing = initialization;
    return initialization.whenComplete(() {
      if (identical(_initializing, initialization)) _initializing = null;
    });
  }

  Future<void> _initialize() async {
    final testDirectory =
        Platform.environment['MEME_SEARCHER_HEADLESS_TEST'] == '1'
        ? Platform.environment['MEME_SEARCHER_TEST_DATA']
        : null;
    _store ??= await LocalLibraryStore.open(
      directory: testDirectory == null ? null : Directory(testDirectory),
      bundledDigests: MemeCatalog.bundledDigests,
    );
    _store!.registerBundledDigests(MemeCatalog.bundledDigests);
    _visualMatcher = await VisualMatcher.load(_bundle);
    final seeds = MemeCatalog.seedAssets
        .map(catalog.seedToAsset)
        .where((seed) => _store!.shouldSeed(seed.id));
    await _store!.upsertAll(seeds);
    _feedback = await MemeFeedbackStore.open(_store!.drawerDirectory);
    _traceStore = await SearchTraceStore.open(_store!.drawerDirectory);
    _initialized = true;
  }

  @override
  Future<SearchResponse> search(SearchRequest request) => _search(request);

  @override
  Stream<SearchResponse> searchProgressively(SearchRequest request) {
    late StreamController<SearchResponse> controller;
    controller = StreamController<SearchResponse>(
      onListen: () {
        unawaited(() async {
          try {
            final response = await _search(
              request,
              onProgress: (partial) {
                if (controller.hasListener) controller.add(partial);
              },
            );
            if (controller.hasListener) controller.add(response);
          } catch (error, stack) {
            if (controller.hasListener) controller.addError(error, stack);
          } finally {
            unawaited(controller.close());
          }
        }());
      },
    );
    return controller.stream;
  }

  /// Most recent local diagnostic traces, newest first. Shared by the app
  /// and MCP since both call [search] through the same code path.
  Future<List<SearchTraceRecord>> recentSearchTraces({int limit = 5}) async {
    await initialize();
    return _traceStore!.recent(limit: limit);
  }

  Future<Directory> mcpDrawerDirectory() async {
    await initialize();
    return _store!.drawerDirectory;
  }

  Future<SearchResponse> searchMcpLibrary(String query, MediaFilter filter) =>
      _search(
        SearchRequest(query: query, scope: SearchScope.library, filter: filter),
        mcpLibrary: true,
      );

  Future<void> recordMemeFeedback({
    required String query,
    required MemeAsset asset,
    required MemeFeedbackKind kind,
    String? correction,
    String? alias,
  }) async {
    await initialize();
    await _feedback.record(
      query: _reactionSearchTerm(query) ?? query,
      asset: asset,
      kind: kind,
      correction: correction,
      alias: alias == null ? null : _reactionSearchTerm(alias) ?? alias,
    );
  }

  String? _reactionSearchTerm(String query) =>
      switch (compactMemeText(query.trim())) {
        'approval' || 'approve' || 'approved' => '승인',
        'onmyway' || '지금간다' => '좋다 지금 간다 기다려라',
        'breakthrough' => '틀깨기',
        _ => null,
      };

  Future<SearchResponse> _search(
    SearchRequest request, {
    bool mcpLibrary = false,
    void Function(SearchResponse)? onProgress,
  }) async {
    await initialize();
    final planner = QueryPlanner(catalog);
    final reaction = _reactionSearchTerm(request.query);
    final feedbackQuery = reaction ?? request.query;
    final plan = planner.plan(
      request,
      learnedScene: _feedback.correctedQueryFor(feedbackQuery),
      lookupQuery: mcpLibrary ? reaction : null,
    );
    final attempts = <SearchAttempt>[];
    final groups = <List<MemeAsset>>[];
    final traceEvents = request.trace ? <CandidateTraceEvent>[] : null;
    final providerTrace = request.trace ? <Map<String, dynamic>>[] : null;
    var localCandidates = const <MemeAsset>[];
    void publish(
      List<List<MemeAsset>> remote,
      List<SearchAttempt> remoteAttempts,
    ) {
      if (onProgress == null) return;
      final quick =
          _filterMedia(
                _ranking.mergeAndRank([...groups, ...remote], plan),
                request.filter,
              )
              .map(
                (asset) => _store!.applyStoredState(
                  asset.isWeb
                      ? asset.copyWith(submittedQuery: request.fullQuery)
                      : asset,
                ),
              )
              .toList();
      if (quick.isEmpty) return;
      onProgress(
        SearchResponse(
          assets: _feedback.rerank(feedbackQuery, quick),
          attempts: [...attempts, ...remoteAttempts],
          scope: request.scope,
        ),
      );
    }

    if (request.scope != SearchScope.web) {
      final local = await library(
        filter: request.filter,
        favoritesOnly: request.favoritesOnly,
        recentOnly: request.recentOnly,
      );
      localCandidates = [
        ...local.where(
          (asset) => !mcpLibrary || asset.origin == 'seed' || asset.favorite,
        ),
        if (!mcpLibrary && !request.favoritesOnly && !request.recentOnly)
          ...await cachedLibrary(filter: request.filter),
        if (mcpLibrary) ..._cachedWebFavorites(request.filter),
      ];
      final matches = <MemeAsset>[];
      for (final asset in localCandidates) {
        if (_matchesLocal(asset, plan)) {
          matches.add(asset);
        } else {
          traceEvents?.add(
            CandidateTraceEvent(
              candidateKey: RankingService.candidateKey(asset),
              engine: 'library',
              stage: CandidateTraceStage.localMismatch,
              reason: 'subject-or-tags',
            ),
          );
        }
      }
      groups.add(matches);
      attempts.add(
        SearchAttempt(
          engine: 'library',
          status: 'ok',
          query: request.query,
          count: groups.last.length,
        ),
      );
    }
    if (request.scope != SearchScope.library) {
      publish(const [], const []);
      final remote = await _webCandidates(
        plan,
        trace: providerTrace,
        onProgress: onProgress == null ? null : publish,
      );
      publish(remote.groups, remote.attempts);
      groups.addAll(remote.groups);
      attempts.addAll(remote.attempts);
    }

    var ranked = await _rankSearch(
      groups,
      request,
      plan,
      traceSink: traceEvents,
    );
    var recovered = false;
    final retry = ranked.isEmpty && !mcpLibrary
        ? planner.retryDialogue(
            plan,
            naverHadNoMatches: attempts.any(
              (attempt) =>
                  attempt.engine == 'naver' &&
                  attempt.status == 'ok' &&
                  attempt.count == 0,
            ),
          )
        : null;
    if (retry != null) {
      // Carry hidden-source evidence forward so it can still veto duplicate URLs.
      final retryGroups = [
        for (final group in groups) group.where(hasHiddenMemeSource).toList(),
      ];
      if (request.scope != SearchScope.web) {
        final local = localCandidates
            .where((asset) => _matchesLocal(asset, retry))
            .toList();
        retryGroups.add(local);
        attempts.add(
          SearchAttempt(
            engine: 'library',
            status: 'ok',
            query: retry.coreTerms.single,
            count: local.length,
          ),
        );
      }
      if (request.scope != SearchScope.library) {
        final engines = {
          for (final attempt in attempts)
            if (attempt.status == 'ok' &&
                attempt.engine == 'naver' &&
                retry.naverQuery != plan.naverQuery)
              attempt.engine,
        };
        if (engines.isNotEmpty) {
          final remote = await _webCandidates(
            retry,
            engines: engines,
            trace: providerTrace,
          );
          retryGroups.addAll(remote.groups);
          attempts.addAll(remote.attempts);
        }
      }
      ranked = await _rankSearch(
        retryGroups,
        request,
        retry,
        traceSink: traceEvents,
      );
      recovered = ranked.isNotEmpty;
    }

    ranked = ranked.map(_store!.applyStoredState).toList(growable: false);
    ranked = _feedback.rerank(feedbackQuery, ranked);
    if (traceEvents != null) {
      final counts = <String, int>{};
      for (final event in traceEvents) {
        counts.update(event.stage.name, (n) => n + 1, ifAbsent: () => 1);
      }
      try {
        await _traceStore!.record(
          SearchTraceRecord(
            recordedAt: DateTime.now(),
            query: sanitizeTraceText(request.fullQuery),
            categories: (plan.memeIntent?.likelyCategories ?? const [])
                .map((category) => category.name)
                .toList(),
            attempts: attempts.map(TraceAttempt.fromSearchAttempt).toList(),
            providers: providerTrace!,
            eventCounts: counts,
            events: traceEvents.take(400).map((e) => e.forStorage()).toList(),
            rankedCandidates: ranked
                .take(200)
                .map(
                  (a) => traceKeyFromCanonical(RankingService.candidateKey(a)),
                )
                .toList(),
          ),
        );
      } on FileSystemException {
        /* A diagnostic write must never break search. */
      }
    }
    final remote = attempts.where((attempt) => attempt.engine != 'library');
    final error =
        ranked.isEmpty || !remote.any((attempt) => attempt.status == 'ok')
        ? _webSearchError(remote, noResults: ranked.isEmpty)
        : null;
    String? message;
    if (ranked.isEmpty && error == null) {
      message = remote.any((attempt) => attempt.status == 'unconfigured')
          ? '검색 조건에 맞는 짤이 없어요. Google 이미지는 연결되어 있지 않아요.'
          : '검색 조건에 맞는 짤이 없어요.';
    } else if (recovered) {
      message =
          retry?.literalNaverRetry == true &&
              ranked.any((asset) => asset.engines.contains('naver'))
          ? '자동으로 붙인 검색어를 빼고 다시 찾은 결과예요.'
          : '대사 일부로 다시 검색한 결과예요.';
    }
    return SearchResponse(
      assets: ranked,
      attempts: attempts,
      scope: request.scope,
      message: message,
      error: error,
    );
  }

  String? _webSearchError(
    Iterable<SearchAttempt> remote, {
    required bool noResults,
  }) {
    final failed = remote.where(
      (a) =>
          a.status == 'failed' ||
          a.status == 'unavailable' ||
          (a.status == 'unconfigured' && a.failure != null),
    );
    final messages = <String>{
      for (final attempt in failed)
        if (attempt.engine == 'google' &&
            attempt.failure == SearchFailure.quotaExceeded)
          'SerpApi 검색 한도에 걸려 Google 이미지를 가져오지 못했어요.'
        else if (attempt.failure == SearchFailure.deviceCaptcha)
          'Google에서 CAPTCHA를 요청했어요. 보조 검색용 SerpApi 키가 연결되어 있지 않아요.'
        else if (attempt.failure == SearchFailure.deviceUnreadable)
          '기기에서 Google 이미지 결과를 읽지 못했어요. 보조 검색용 SerpApi 키가 연결되어 있지 않아요.'
        else if (attempt.engine == 'google')
          'Google 이미지 검색에 실패했어요.'
        else if (attempt.engine == 'naver')
          '네이버 이미지 검색에 실패했어요.',
    };
    if (messages.isEmpty) return null;
    if (noResults &&
        remote.any((a) => a.engine == 'naver' && a.status == 'ok') &&
        !failed.any((a) => a.engine == 'naver')) {
      messages.add('네이버에서는 조건에 맞는 짤이 없어요.');
    }
    return messages.join(' ');
  }

  Future<List<MemeAsset>> _rankSearch(
    List<List<MemeAsset>> groups,
    SearchRequest request,
    QueryPlan plan, {
    List<CandidateTraceEvent>? traceSink,
  }) async {
    List<MemeAsset> ranked;
    if (traceSink == null) {
      ranked = _ranking.mergeAndRank(groups, plan);
    } else {
      final traced = _ranking.mergeAndRankTraced(groups, plan);
      traceSink.addAll(
        plan.relaxedDialogue
            ? traced.events.map((e) => e.onRetry())
            : traced.events,
      );
      ranked = traced.assets;
    }
    // Only web candidates carry the user's exact words into a future cache
    // record. A local cache search must not rewrite its original provenance.
    ranked = ranked
        .map(
          (asset) => asset.isWeb
              ? asset.copyWith(submittedQuery: request.fullQuery)
              : asset,
        )
        .toList(growable: false);
    if (request.scope != SearchScope.library &&
        (plan.familyId != null || request.filter == MediaFilter.gif)) {
      ranked = await _probeVisual(ranked, plan);
    }
    if (request.filter != MediaFilter.all) {
      final beforeFilter = ranked.map(RankingService.candidateKey).toSet();
      ranked = _filterMedia(
        await _resolveSearchFormats(ranked),
        request.filter,
      );
      if (traceSink != null) {
        final afterFilter = ranked.map(RankingService.candidateKey).toSet();
        for (final key in beforeFilter.difference(afterFilter)) {
          traceSink.add(
            CandidateTraceEvent(
              candidateKey: key,
              engine: '',
              stage: CandidateTraceStage.filteredOut,
              reason: 'media-filter',
              pass: plan.relaxedDialogue ? 2 : 1,
            ),
          );
        }
      }
    }
    return ranked;
  }

  Future<List<MemeAsset>> _resolveSearchFormats(List<MemeAsset> ranked) async {
    final resolved = <String, String>{};
    await Future.wait<void>(
      ranked.where((asset) => asset.isWeb && asset.displayFormat == null).map((
        asset,
      ) async {
        final format = await probeWebFormat(asset);
        if (format != null) resolved[asset.id] = format;
      }),
    ).timeout(const Duration(seconds: 4), onTimeout: () => const <void>[]);
    return [
      for (final asset in ranked)
        if (resolved[asset.id] case final format?)
          asset.copyWith(formatHint: format)
        else
          asset,
    ];
  }

  // Reuse paid provider responses while rebuilding local matches from the
  // current drawer. A promotion or eviction must be visible immediately.
  Future<_CachedSearch> _webCandidates(
    QueryPlan plan, {
    Set<String>? engines,
    List<Map<String, dynamic>>? trace,
    void Function(List<List<MemeAsset>>, List<SearchAttempt>)? onProgress,
  }) async {
    final google = engines == null || engines.contains('google');
    final naver = engines == null || engines.contains('naver');
    final cacheKey =
        '${plan.filter == MediaFilter.gif}|${plan.similar}|${plan.isKorean}|'
        '${plan.providerQuery}|${plan.naverQuery}|${plan.googleRecentDays}|'
        '$google|$naver|${plan.relaxedDialogue}|${plan.literalNaverRetry}';
    final cutoff = DateTime.now().subtract(const Duration(seconds: 60));
    _cache.removeWhere((_, value) => value.at.isBefore(cutoff));
    final cached = _cache[cacheKey];
    if (cached != null) {
      trace?.add({
        'pass': plan.relaxedDialogue ? 'retry' : 'initial',
        'cacheHit': true,
        ...cached.trace,
      });
      return cached;
    }
    final inFlight = _inFlightWeb[cacheKey];
    if (inFlight != null) {
      final shared = await inFlight;
      trace?.add({
        'pass': plan.relaxedDialogue ? 'retry' : 'initial',
        'shared': true,
        ...shared.trace,
      });
      return shared;
    }
    final future = _collectWebCached(
      cacheKey,
      plan,
      google,
      naver,
      trace,
      onProgress,
    );
    _inFlightWeb[cacheKey] = future;
    return future.whenComplete(() {
      _inFlightWeb.remove(cacheKey);
    });
  }

  Future<_CachedSearch> _collectWebCached(
    String cacheKey,
    QueryPlan plan,
    bool google,
    bool naver,
    List<Map<String, dynamic>>? trace,
    void Function(List<List<MemeAsset>>, List<SearchAttempt>)? onProgress,
  ) async {
    final stats = <String, int>{};
    final samples = <String, List<Map<String, dynamic>>>{};
    Future<_CachedSearch> run() => _fetchWeb(plan, google, naver, onProgress);
    // Keep the bounded collection snapshot with its short-lived cache entry.
    // A later traced cache hit can be explained without another paid search.
    final fresh = await CollectorTrace.capture(
      run,
      onEvent: (event) {
        final key = '${event.engine}.${event.outcome}';
        stats.update(key, (n) => n + 1, ifAbsent: () => 1);
        final bucket = samples.putIfAbsent(event.engine, () => []);
        if (bucket.length < 160)
          bucket.add({
            'id': event.candidateId,
            'rawRank': event.rawRank,
            'outcome': event.outcome,
            if (event.title != null) 'title': event.title,
            if (event.sourceHost != null) 'sourceHost': event.sourceHost,
          });
      },
    );
    final summary = <String, dynamic>{
      'observed': true,
      'counts': stats,
      'samples': samples,
    };
    trace?.add({
      'pass': plan.relaxedDialogue ? 'retry' : 'initial',
      'cacheHit': false,
      ...summary,
    });
    return _cache[cacheKey] = _CachedSearch(
      fresh.at,
      fresh.groups,
      fresh.attempts,
      summary,
    );
  }

  Future<_CachedSearch> _fetchWeb(
    QueryPlan plan,
    bool google,
    bool naver,
    void Function(List<List<MemeAsset>>, List<SearchAttempt>)? onProgress,
  ) async {
    final groups = <List<MemeAsset>>[];
    final attempts = <SearchAttempt>[];
    final tasks = <Future<void>>[];
    void publish() => onProgress?.call([
      for (final group in groups) List.of(group),
    ], List.of(attempts));
    if (google)
      tasks.add(_collectGoogle(plan, groups, attempts).then((_) => publish()));
    if (naver && _naverSearch == null) {
      attempts.add(
        SearchAttempt(
          engine: 'naver',
          status: 'unavailable',
          query: plan.naverQuery,
        ),
      );
    } else if (naver) {
      tasks.add(
        _collect(
          'naver',
          plan,
          () => _naverSearch!(plan),
          groups,
          attempts,
        ).then((_) => publish()),
      );
    }
    await Future.wait(tasks);
    return _CachedSearch(DateTime.now(), groups, attempts);
  }

  Future<void> _collectGoogle(
    QueryPlan plan,
    List<List<MemeAsset>> groups,
    List<SearchAttempt> attempts,
  ) async {
    final direct = _directGoogleSearch;
    SearchFailure? deviceFailure;
    if (direct != null) {
      DeviceGoogleResult page;
      try {
        page = await direct(plan);
      } catch (_) {
        page = const DeviceGoogleResult(DeviceGoogleStatus.unreadable);
      }
      CollectorTrace.emit(
        CollectorTraceEvent(
          engine: 'google',
          rawRank: 0,
          pass: plan.relaxedDialogue ? 2 : 1,
          outcome: 'device-${page.status.name}',
        ),
      );
      if (page.status == DeviceGoogleStatus.results ||
          page.status == DeviceGoogleStatus.empty) {
        await _collect(
          'google',
          plan,
          () async => page.assets,
          groups,
          attempts,
        );
        return;
      }
      deviceFailure = page.status == DeviceGoogleStatus.captcha
          ? SearchFailure.deviceCaptcha
          : SearchFailure.deviceUnreadable;
    }
    // Reading credentials can itself fail. Keep that failure inside Google's
    // leg so an available Naver response or a local match still gets ranked.
    String? key;
    try {
      key = await readSerpApiKey();
    } catch (_) {
      attempts.add(
        SearchAttempt(
          engine: 'google',
          status: 'failed',
          query: plan.providerQuery,
        ),
      );
      return;
    }
    final paid = _googleSearch;
    if (paid == null || key == null || key.isEmpty) {
      attempts.add(
        SearchAttempt(
          engine: 'google',
          status: 'unconfigured',
          query: plan.providerQuery,
          failure: deviceFailure,
        ),
      );
      return;
    }
    final credential = key;
    await _collect(
      'google',
      plan,
      () async {
        if (direct != null) {
          final recent = _recentQuota;
          // The account endpoint is free. A failed balance lookup does not imply
          // the search credits have run out; the provider has the final say.
          SerpApiQuota? balance;
          if (recent != null &&
              recent.key == credential &&
              DateTime.now().difference(recent.at) <
                  const Duration(minutes: 1)) {
            balance = recent.value;
          } else {
            try {
              balance = await _refreshBalance(credential);
            } catch (_) {}
          }
          final remaining =
              balance?.totalRemaining ??
              (balance?.monthlyRemaining != null
                  ? balance!.monthlyRemaining! + (balance.extraCredits ?? 0)
                  : null);
          if (remaining == 0) throw SerpApiSearchQuotaException();
          CollectorTrace.emit(
            CollectorTraceEvent(
              engine: 'google',
              rawRank: 0,
              pass: plan.relaxedDialogue ? 2 : 1,
              outcome: 'serpapi-fallback',
            ),
          );
        }
        return paid(plan, credential);
      },
      groups,
      attempts,
    );
  }

  Future<List<MemeAsset>> _probeVisual(
    List<MemeAsset> assets,
    QueryPlan plan,
  ) async {
    final targets = _ranking.probeTargets(
      assets.where((asset) => asset.isWeb).toList(),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    var next = 0;
    final completed = <String, _ProbedAsset>{};
    Future<_ProbedAsset?> inspect(MemeAsset asset) async {
      try {
        final url = asset.isPreviewOnly ? asset.previewUrl : asset.originalUrl;
        if (url == null || url.isEmpty) return null;
        // Only opening a result should add a new entry to the temporary shelf.
        final media = await _loadWebImage(
          asset,
          url,
          previewOnly: asset.isPreviewOnly,
          cacheResult: false,
        );
        final tags = <String>{
          ...plan.tagIds,
          ...plan.tagTerms,
          ...asset.tags.map((tag) => tag.id),
          ...asset.tags.map((tag) => tag.label),
        };
        final score = await _visualMatcher?.score(
          media.bytes,
          plan.familyId,
          tags: tags,
        );
        final result = _ProbedAsset(media.asset, score);
        return result;
      } catch (_) {
        return null;
      }
    }

    Future<_ProbedAsset?> probe() async {
      if (next >= targets.length || DateTime.now().isAfter(deadline))
        return null;
      final asset = targets[next++];
      final key =
          '${RankingService.candidateKey(asset)}|${plan.familyId}|'
          '${({...plan.tagIds, ...plan.tagTerms}.toList()..sort()).join(',')}';
      if (_visualProbes.length >= 64 && !_visualProbes.containsKey(key)) {
        _visualProbes.remove(_visualProbes.keys.first);
      }
      final pending = _visualProbes.putIfAbsent(key, () => inspect(asset));
      final result = await pending;
      if (result != null && DateTime.now().isBefore(deadline)) {
        completed[asset.id] = result;
      }
      return result;
    }

    Future<void> worker() async {
      while (DateTime.now().isBefore(deadline) && next < targets.length) {
        await probe();
      }
    }

    await Future.wait(List.generate(4, (_) => worker()))
        .timeout(const Duration(seconds: 3), onTimeout: () => const <void>[]);
    final byId = Map<String, _ProbedAsset>.unmodifiable(completed);
    return _ranking.rank(
      assets.map((asset) {
        final probed = byId[asset.id];
        return probed == null
            ? asset
            : asset.copyWith(
                format: probed.asset.format,
                mime: probed.asset.mime,
                width: probed.asset.width,
                height: probed.asset.height,
                frames: probed.asset.frames,
                bytes: probed.asset.bytes,
                animated: probed.asset.animated,
                motionVerified: probed.asset.motionVerified,
                verified: probed.asset.verified,
                inspectionStatus: probed.asset.inspectionStatus,
                inspectionReason: probed.asset.inspectionReason,
                visualScore: probed.score,
              );
      }).toList(),
      plan,
    );
  }

  Future<void> _collect(
    String engine,
    QueryPlan plan,
    Future<List<MemeAsset>> Function() action,
    List<List<MemeAsset>> groups,
    List<SearchAttempt> attempts,
  ) async {
    final query = engine == 'naver' ? plan.naverQuery : plan.providerQuery;
    try {
      final candidates = await action();
      final results = <MemeAsset>[];
      for (final asset in candidates) {
        if (hasHiddenMemeSource(asset) ||
            ((engine == 'naver' || plan.matchesRequiredWebTerms(asset)) &&
                (!plan.relaxedDialogue ||
                    plan.matchesRelaxedWebResult(asset)))) {
          results.add(asset);
        } else {
          traceCollectedCandidate(
            asset,
            engine: engine,
            rawRank: asset.originalProviderRank,
            pass: plan.relaxedDialogue ? 2 : 1,
            outcome: 'required-or-retry-mismatch',
          );
        }
      }
      groups.add([
        for (final item in results)
          item.copyWith(
            aliases: {
              ...item.aliases,
              if (plan.words.isNotEmpty) plan.words,
              ...plan.tagTerms,
            }.toList(),
          ),
      ]);
      attempts.add(
        SearchAttempt(
          engine: engine,
          status: 'ok',
          query: query,
          count: results.length,
        ),
      );
    } catch (error) {
      attempts.add(
        SearchAttempt(
          engine: engine,
          status: 'failed',
          query: query,
          failure: error is SerpApiSearchQuotaException
              ? SearchFailure.quotaExceeded
              : null,
        ),
      );
    }
  }

  bool _matchesLocal(MemeAsset asset, QueryPlan plan) {
    final value = compactMemeText(
      '${asset.title} ${asset.submittedQuery ?? ''} ${asset.familyName ?? ''} ${asset.variant ?? ''} ${asset.aliases.join(' ')} ${asset.tags.map((tag) => tag.label).join(' ')}',
    );
    final core = plan.coreTerms
        .where((term) => term.isNotEmpty)
        .map(compactMemeText);
    final tags = plan.tagTerms
        .where((term) => term.isNotEmpty)
        .map(compactMemeText);
    final familyMatch =
        plan.familyId != null && asset.familyId == plan.familyId;
    final phraseMatch = plan.learnedSceneTerms.isEmpty
        ? core.every(value.contains)
        : plan.matchesLearnedScene(value);
    final knownSubject = plan.memeIntent?.matchesKnownSubject(value) ?? false;
    return (familyMatch || phraseMatch || knownSubject) &&
        tags.every(value.contains);
  }

  @override
  Future<List<MemeAsset>> library({
    MediaFilter filter = MediaFilter.all,
    bool favoritesOnly = false,
    bool recentOnly = false,
  }) async {
    await initialize();
    var items = recentOnly
        ? _store!.recentAssets()
        : favoritesOnly
        ? _store!.favorites()
        : _store!.all();
    if (favoritesOnly && recentOnly) {
      items = items.where((item) => item.favorite).toList();
    }
    return _filterMedia(items, filter);
  }

  @override
  Future<List<MemeAsset>> cachedLibrary({
    MediaFilter filter = MediaFilter.all,
  }) async {
    await initialize();
    return _filterMedia(_store!.cachedAssets(), filter);
  }

  List<MemeAsset> _cachedWebFavorites(MediaFilter filter) {
    final items = <MemeAsset>[];
    for (final favorite in _store!.favorites()) {
      final url = favorite.originalUrl;
      if (!favorite.isWeb ||
          url == null ||
          favorite.isPreviewOnly ||
          hasHiddenMemeSource(favorite)) {
        continue;
      }
      for (final cached in _store!.filesForUrl(url, previewOnly: false)) {
        if (cached.filePath == null) continue;
        items.add(cached.copyWith(favorite: true));
        break;
      }
    }
    return _filterMedia(items, filter);
  }

  List<MemeAsset> _filterMedia(List<MemeAsset> items, MediaFilter filter) {
    return items
        .where(
          (item) =>
              !hasHiddenMemeSource(item) &&
              switch (filter) {
                MediaFilter.all => true,
                MediaFilter.gif => item.isGif,
                MediaFilter.staticImage =>
                  !item.isGif && (!item.isWeb || item.displayFormat != null),
              },
        )
        .toList();
  }

  @override
  Future<MediaFile> loadMedia(
    MemeAsset asset, {
    bool preferCached = true,
    bool allowDownload = true,
  }) async {
    await initialize();
    if (_store!.isSeedDeleted(asset.id)) {
      // A stale visible card must not materialize bytes for a sample that the
      // user just removed.  Already-loaded MediaFile values can still be
      // explicitly saved again through saveToLibrary.
      throw StateError('Local asset was removed.');
    }
    if (preferCached && asset.filePath != null) {
      final local = await _readLocal(asset, asset.filePath!);
      if (local != null) return local;
    }
    if (asset.bundledAssetPath != null) {
      final data = await _bundle.load(asset.bundledAssetPath!);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final path = await _store!.persistBytes(
        bytes,
        asset.format?.toLowerCase() ?? 'bin',
      );
      return MediaFile(
        bytes: bytes,
        path: path,
        asset: asset.copyWith(filePath: path),
      );
    }
    if (!allowDownload) throw StateError('Local media is unavailable.');
    final url = asset.isPreviewOnly ? asset.previewUrl : asset.originalUrl;
    if (url == null || url.isEmpty)
      throw StateError('Media has no original URL.');
    return _loadWebImage(
      asset,
      url,
      previewOnly: asset.isPreviewOnly,
      reuse: preferCached,
    );
  }

  Future<MediaFile?> _readLocal(
    MemeAsset asset,
    String path, {
    bool touchCache = true,
  }) async {
    try {
      final bytes = await File(path).readAsBytes();
      // A web candidate can resolve to an existing cache file. In that case
      // refresh both LRU access and the exact query that produced this hit.
      if (touchCache) {
        await _store!.touchCached(
          path,
          submittedQuery: asset.isWeb ? asset.submittedQuery : null,
        );
      }
      return MediaFile(
        bytes: bytes,
        path: path,
        asset: asset.copyWith(filePath: path),
      );
    } on PathNotFoundException {
      // The cache may have evicted this card since the results were drawn.
      return null;
    }
  }

  @override
  Future<String?> probeWebFormat(MemeAsset asset) {
    final url = asset.originalUrl;
    if (!asset.isWeb || url == null || asset.displayFormat != null) {
      return Future.value(asset.displayFormat);
    }
    final cached = _formatProbes[url];
    if (cached != null) return cached;
    final slot = _nextFormatSlot++ % _formatProbeSlots.length;
    final probe = _formatProbeSlots[slot].then((_) async {
      try {
        return MediaInspector.signatureFormat(
          await _downloader.readPrefix(url),
        );
      } catch (_) {
        return null;
      }
    });
    _formatProbeSlots[slot] = probe.then<void>((_) {});
    if (_formatProbes.length >= 128)
      _formatProbes.remove(_formatProbes.keys.first);
    return _formatProbes[url] = probe;
  }

  @override
  Future<MediaFile> loadPreviewMedia(MemeAsset asset) {
    final url = asset.previewUrl;
    if (!asset.isWeb || url == null || url == asset.originalUrl) {
      throw StateError('No separate web preview.');
    }
    return _loadWebImage(asset, url, previewOnly: true);
  }

  Future<MediaFile> _loadWebImage(
    MemeAsset asset,
    String url, {
    required bool previewOnly,
    bool reuse = true,
    bool cacheResult = true,
  }) async {
    await initialize();
    if (reuse) {
      for (final item
          in _store!.filesForUrl(url, previewOnly: previewOnly).toList()) {
        final snapshot = asset.copyWith(
          format: item.format,
          mime: item.mime,
          width: item.width,
          height: item.height,
          frames: item.frames,
          bytes: item.bytes,
          animated: item.animated,
          verified: item.verified,
          motionVerified: item.motionVerified,
          inspectionStatus: item.inspectionStatus,
          inspectionReason: item.inspectionReason,
          isPreviewOnly: item.isPreviewOnly,
          aliases: {...item.aliases, ...asset.aliases}.toList(),
        );
        final local = await _readLocal(
          snapshot,
          item.filePath!,
          touchCache: cacheResult,
        );
        if (local != null) {
          if (cacheResult && !previewOnly) {
            await _refreshRecentOriginal(local.asset);
          }
          return local;
        }
      }
    }
    final bytes = await _downloader.download(url);
    final inspection = await MediaInspector.inspectMotion(bytes);
    if (inspection.format == 'UNKNOWN' ||
        inspection.reason == 'canvas-too-large' ||
        inspection.reason == 'animation-budget-exceeded') {
      throw StateError('Media failed safety inspection.');
    }
    final inspected = asset.copyWith(
      format: inspection.format,
      mime: 'image/${inspection.format.toLowerCase()}',
      width: inspection.width,
      height: inspection.height,
      frames: inspection.frames,
      animated: inspection.animated,
      motionVerified: inspection.motionVerified,
      verified: true,
      bytes: bytes.length,
      isPreviewOnly: previewOnly,
      inspectionStatus: inspection.animated ? 'animated' : 'static',
      inspectionReason: inspection.reason,
    );
    final media = MediaFile(bytes: bytes, path: '', asset: inspected);
    if (!cacheResult) return media;
    final cached = await _store!.cacheMedia(media, previewOnly: previewOnly);
    if (!previewOnly) await _refreshRecentOriginal(cached.asset);
    return cached;
  }

  Future<void> _refreshRecentOriginal(MemeAsset asset) async {
    try {
      await _store!.refreshRecentAsset(asset);
    } catch (_) {
      // Recent history is best-effort; a storage failure must not block media.
    }
  }

  @override
  Future<MemeAsset> saveToLibrary(
    MediaFile file, {
    String? title,
    String? familyId,
    String? familyName,
    List<MemeTag> tags = const [],
    List<String> aliases = const [],
  }) async {
    await initialize();
    final asset = file.asset.copyWith(
      title: title ?? file.asset.title,
      familyId: familyId ?? file.asset.familyId,
      familyName: familyName ?? file.asset.familyName,
      tags: tags.isEmpty ? file.asset.tags : tags,
      aliases: aliases.isEmpty ? file.asset.aliases : aliases,
    );
    return _store!.keepMedia(
      MediaFile(bytes: file.bytes, path: file.path, asset: asset),
    );
  }

  @override
  Future<bool> copyAndKeep(
    MediaFile file,
    Future<bool> Function(MediaFile) copy,
  ) async {
    await initialize();
    if (_store!.byId(file.asset.id) != null &&
        !file.asset.isWeb &&
        file.asset.origin != 'cache') {
      return copy(file);
    }
    return _store!.copyAndKeep(file, copy);
  }

  @override
  Future<MemeAsset> toggleFavorite(String assetId, {MemeAsset? asset}) async {
    await initialize();
    final updated = await _store!.toggleFavorite(assetId, asset: asset);
    return updated;
  }

  @override
  Future<void> markRecent(String assetId, {MemeAsset? asset}) async {
    await initialize();
    await _store!.recent(assetId, asset: asset);
  }

  @override
  Future<int> deleteLocalAssets(Iterable<String> assetIds) async {
    await initialize();
    return _store!.deleteLocalAssets(assetIds);
  }

  @override
  Future<List<String>> recentSearches() async {
    await initialize();
    return _store!.recentSearches;
  }

  @override
  Future<void> recordSearch(String query) async {
    await initialize();
    await _store!.recordSearch(query);
  }

  @override
  Future<SettingsState> settings() async {
    final secure = await _secureStorage.read(key: _serpKeyName);
    final environment = Platform.environment['SERPAPI_API_KEY'];
    return SettingsState(
      serpApiConfigured: (secure ?? environment ?? '').isNotEmpty,
      serpApiSetupDeferred:
          await _secureStorage.read(key: _setupDeferredName) == '1',
      serpApiKeySource: (secure ?? '').isNotEmpty
          ? 'app'
          : (environment ?? '').isNotEmpty
          ? 'environment'
          : 'none',
    );
  }

  static const _serpKeyName = 'serpapi_api_key';
  static const _setupDeferredName = 'serpapi_setup_deferred';
  @override
  Future<String?> readSerpApiKey() async =>
      await _secureStorage.read(key: _serpKeyName) ??
      Platform.environment['SERPAPI_API_KEY'];

  @override
  Future<SerpApiQuota?> readSerpApiQuota() async {
    final key = await readSerpApiKey();
    if (key == null || key.isEmpty) return null;
    return _refreshBalance(key);
  }

  Future<SerpApiQuota> _refreshBalance(String key) async {
    final balance = await _fetchQuota(key);
    _recentQuota = (key: key, at: DateTime.now(), value: balance);
    return balance;
  }

  @override
  Future<void> writeSerpApiKey(String key) async {
    final trimmed = key.trim();
    await _verifyKey(trimmed);
    await _secureStorage.write(key: _serpKeyName, value: trimmed);
    _cache.clear();
  }

  @override
  Future<void> deferSerpApiSetup() =>
      _secureStorage.write(key: _setupDeferredName, value: '1');

  @override
  Future<void> deleteSerpApiKey() async {
    await deferSerpApiSetup();
    await _secureStorage.delete(key: _serpKeyName);
    _cache.clear();
  }
}

class _CachedSearch {
  const _CachedSearch(
    this.at,
    this.groups,
    this.attempts, [
    this.trace = const {},
  ]);
  final DateTime at;
  final List<List<MemeAsset>> groups;
  final List<SearchAttempt> attempts;
  final Map<String, dynamic> trace;
}

class _ProbedAsset {
  const _ProbedAsset(this.asset, this.score);
  final MemeAsset asset;
  final num? score;
}
