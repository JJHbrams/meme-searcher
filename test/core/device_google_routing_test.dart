import 'dart:io';
import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/core/device_app_services.dart';
import 'package:meme_searcher/core/device_google_images.dart';
import 'package:meme_searcher/core/local_library_store.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/query_plan.dart';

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

  DeviceAppServices app(FutureOr<DeviceGoogleResult> Function(QueryPlan) direct,
      {Future<List<MemeAsset>> Function(QueryPlan, String)? paid,
      Future<List<MemeAsset>> Function(QueryPlan)? naver}) => DeviceAppServices(
        store: store,
        directGoogleSearch: (plan) async => direct(plan),
        googleSearch: paid,
        naverSearch: naver ?? (_) async => const [],
      );

  test('direct results work without a key and filtered or empty pages never pay', () async {
    var paid = 0;
    final result = await app(
      (_) => const DeviceGoogleResult(DeviceGoogleStatus.results, [
        MemeAsset(id: 'direct', title: 'gru plan', origin: 'web', engines: ['google']),
      ]),
      paid: (_, __) async { paid++; return const []; },
    ).search(const SearchRequest(query: 'gru plan', scope: SearchScope.web));
    expect(result.assets.map((x) => x.id), contains('direct'));
    expect(paid, 0);
  });

  test('unreadable falls back once when key exists; library-only never routes', () async {
    FlutterSecureStorage.setMockInitialValues({'serpapi_api_key': 'k'});
    var direct = 0, paid = 0;
    final service = app(
      (_) { direct++; return const DeviceGoogleResult(DeviceGoogleStatus.unreadable); },
      paid: (_, __) async { paid++; return const []; },
    );
    await service.search(const SearchRequest(query: 'gru', scope: SearchScope.web));
    expect(direct, 1); expect(paid, 1);
    await service.search(const SearchRequest(query: 'gru', scope: SearchScope.library));
    expect(direct, 1); expect(paid, 1);
  });

  test('identical concurrent direct searches share one collection and retain naver', () async {
    var direct = 0, naver = 0;
    final service = app(
      (_) async { direct++; await Future<void>.delayed(const Duration(milliseconds: 20)); return const DeviceGoogleResult(DeviceGoogleStatus.empty); },
      naver: (_) async { naver++; return const [MemeAsset(id: 'naver', title: 'gru', origin: 'web', engines: ['naver'])]; },
    );
    final pair = await Future.wait([service.search(const SearchRequest(query: 'gru')), service.search(const SearchRequest(query: 'gru'))]);
    expect(direct, 1); expect(naver, 1); expect(pair.first.assets.map((x) => x.id), contains('naver'));
  });
}
