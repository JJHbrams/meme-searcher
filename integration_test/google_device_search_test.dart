import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meme_searcher/core/device_app_services.dart';
import 'package:meme_searcher/core/local_library_store.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/catalog.dart';
import 'package:meme_searcher/core/query_plan.dart';

// One real WebView search, in an isolated drawer, with no paid credentials.
// flutter test -d <device> --dart-define=RUN_DEVICE_GOOGLE_LIVE=true integration_test/google_device_search_test.dart
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const live = bool.fromEnvironment('RUN_DEVICE_GOOGLE_LIVE');
  testWidgets('Google Images results join the local drawer without an API key', (
    tester,
  ) async {
    const query = "Gru's Plan 템플릿";
    final scratch = await Directory.systemTemp.createTemp(
      'device-google-live-',
    );
    addTearDown(() => scratch.delete(recursive: true));
    final store = await LocalLibraryStore.open(directory: scratch);
    await store.upsertAll([
      const MemeAsset(
        id: 'local-control',
        title: query,
        origin: 'library',
        aliases: ['gru', 'plan', '템플릿'],
      ),
    ]);
    final services = _NoKeyApp(store);
    // ignore: avoid_print
    print(
      'DEVICE_GOOGLE query=${QueryPlanner(MemeCatalog.bundled).plan(const SearchRequest(query: query)).providerQuery}',
    );
    final result = await services.search(
      const SearchRequest(query: query, trace: true),
    );
    final google = result.assets
        .where((a) => a.engines.contains('google'))
        .toList();
    final traces = await services.recentSearchTraces(limit: 1);
    final counts = traces.first.providers.map((p) => p['counts']).toList();
    // This is test output. No account credentials or local paths are emitted.
    // ignore: avoid_print
    print(
      'DEVICE_GOOGLE platform=${Platform.operatingSystem} google=${google.length} local=${result.assets.any((a) => a.id == "local-control")} attempts=${result.attempts.map((a) => "${a.engine}:${a.status}:${a.count}").join(",")} trace=$counts first=${google.take(3).map((a) => a.title).join(" | ")}',
    );
    expect(result.assets.any((a) => a.id == 'local-control'), isTrue);
    expect(
      google,
      isNotEmpty,
      reason: 'No usable Google cards returned: $counts',
    );
    expect(
      google
          .take(3)
          .any(
            (a) =>
                a.title.toLowerCase().contains('gru') &&
                a.originalUrl != null &&
                a.sourceUrl != null,
          ),
      isTrue,
    );
    if (const bool.fromEnvironment('RUN_NAVER_MIXED_LIVE')) {
      const korean = '김두한 사딸라';
      await store.upsertAll([
        const MemeAsset(id: 'local-korean', title: korean, origin: 'library'),
      ]);
      final mixed = await services.search(const SearchRequest(query: korean));
      final engineCounts = {
        for (final name in ['google', 'naver'])
          name: mixed.assets.where((a) => a.engines.contains(name)).length,
      };
      // ignore: avoid_print
      print(
        'MIXED_LIVE $korean $engineCounts local=${mixed.assets.any((a) => a.id == "local-korean")}',
      );
      expect(engineCounts.values.every((count) => count > 0), isTrue);
      expect(mixed.assets.any((a) => a.id == 'local-korean'), isTrue);
    }
  }, skip: !live || !(Platform.isWindows || Platform.isAndroid));
}

class _NoKeyApp extends DeviceAppServices {
  _NoKeyApp(LocalLibraryStore store) : super(store: store);

  @override
  Future<String?> readSerpApiKey() async => null;
}
