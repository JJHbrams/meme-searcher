import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/core/catalog.dart';
import 'package:meme_searcher/core/device_google_images.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/query_plan.dart';

void main() {
  final plan = QueryPlanner(MemeCatalog.bundled)
      .plan(const SearchRequest(query: '그루 템플릿', filter: MediaFilter.gif));

  test(
    'Google search URL preserves provider query, locale and media constraint',
    () {
      final url = DeviceGoogleImagesCollector.searchUrl(plan);
      expect(url.host, 'www.google.com');
      expect(url.queryParameters['q'], plan.providerQuery);
      expect(url.queryParameters['tbs'], contains('ift:gif'));
      expect(url.queryParameters['hl'], 'ko');
    },
  );

  test(
    'explicit empty is distinct from malformed or unreadable result cards',
    () {
      DeviceGoogleStatus decode(Object? value) =>
          DeviceGoogleImagesCollector.decode(value, plan).status;
      expect(decode('{"status":"empty"}'), DeviceGoogleStatus.empty);
      expect(decode({'status': 'captcha'}), DeviceGoogleStatus.captcha);
      for (final malformed in [
        null,
        '{',
        {},
        {'status': 'results', 'items': []},
        {
          'status': 'results',
          'items': [
            {'original': 'file:///broken'},
          ],
        },
      ]) {
        expect(decode(malformed), DeviceGoogleStatus.unreadable);
      }
    },
  );
}
