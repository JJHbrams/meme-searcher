import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/core/meme_search_rules.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/catalog.dart';
import 'package:meme_searcher/core/query_plan.dart';

void main() {
  final activeDate = DateTime(2026, 11, 27);

  group('five-intent category evidence', () {
    test(
      'changing the requested form reverses the order for an unseen subject',
      () {
        const scene = MemeAsset(
          id: 'clip',
          origin: 'web',
          title: 'Paper lantern original scene',
        );
        const remake = MemeAsset(
          id: 'remake',
          origin: 'web',
          title: 'Paper lantern parody',
        );
        const unrelated = MemeAsset(
          id: 'other',
          origin: 'web',
          title: 'Another original scene',
        );
        final original = MemeSearchIntent.resolve(
          'Paper lantern 원본',
          activeDate,
        );
        final parody = MemeSearchIntent.resolve(
          'Paper lantern 패러디',
          activeDate,
        );
        expect(original.subject, 'paper lantern');
        expect(
          original.candidateScore(scene),
          greaterThan(original.candidateScore(remake)),
        );
        expect(
          parody.candidateScore(remake),
          greaterThan(parody.candidateScore(scene)),
        );
        expect(
          original.candidateScore(unrelated),
          lessThan(original.candidateScore(remake)),
        );
      },
    );

    test('classic and recent requests keep the same subject and different time range', () {
      const planner = QueryPlanner(MemeCatalog.bundled);
      final classic = planner.plan(
        const SearchRequest(query: '고전 Paper lantern'),
      );
      final recent = planner.plan(
        const SearchRequest(query: '요즘 Paper lantern'),
      );
      expect(classic.coreTerms, recent.coreTerms);
      expect(classic.googleRecentDays, isNull);
      expect(recent.googleRecentDays, 30);
    });
    test('unregistered Korean dialogue prefers the original scene', () {
      final intent = MemeSearchIntent.resolve('내가 고자라니', activeDate);
      expect(intent.likelyCategories, [MemeIntentCategory.originalScene]);
    });

    test(
      'a query explicitly requesting a derivative selects the parody category',
      () {
        final intent = MemeSearchIntent.resolve('이거 합성 짤이라니', activeDate);
        expect(intent.isUnregisteredKoreanDialogue, isTrue);
        expect(intent.prefersOriginalScenes, isFalse);
        expect(intent.likelyCategories, [MemeIntentCategory.parodyChallenge]);
      },
    );

    test(
      'a known scene/template profile keeps template and scene together',
      () {
        final intent = MemeSearchIntent.resolve('rickroll', activeDate);
        expect(intent.profile, isNotNull);
        expect(intent.likelyCategories, [
          MemeIntentCategory.representativeTemplate,
          MemeIntentCategory.originalScene,
        ]);
      },
    );

    test('an active trend keeps the person/issue and parody readings', () {
      final intent = MemeSearchIntent.resolve('Jensen Huang', activeDate);
      expect(intent.trend, isNotNull);
      expect(intent.likelyCategories, [
        MemeIntentCategory.personWorkIssue,
        MemeIntentCategory.parodyChallenge,
      ]);
    });

    test('an unregistered name reads as person/work/issue', () {
      final intent = MemeSearchIntent.resolve('Pedro Pascal', activeDate);
      expect(intent.profile, isNull);
      expect(intent.likelyCategories, [MemeIntentCategory.personWorkIssue]);
    });

    test('a generic phrase falls back to catchphrase and template', () {
      final intent = MemeSearchIntent.resolve('슬픈 표정 짤', activeDate);
      expect(intent.profile, isNull);
      expect(intent.likelyCategories, [
        MemeIntentCategory.catchphraseReaction,
        MemeIntentCategory.representativeTemplate,
      ]);
    });
  });
}
