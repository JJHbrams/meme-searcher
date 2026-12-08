import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/core/catalog.dart';
import 'package:meme_searcher/core/models.dart';
import 'package:meme_searcher/core/query_plan.dart';
import 'package:meme_searcher/core/ranking_service.dart';
import 'package:meme_searcher/core/search_trace.dart';

void main() {
  const ranking = RankingService();
  final plan = QueryPlanner(MemeCatalog.bundled)
      .plan(const SearchRequest(query: '좋다 지금 간다 기다려라', tags: ['헬다2']));
  test('required context accepts Korean and English community tag aliases', () {
    final approved = QueryPlanner(MemeCatalog.bundled)
        .plan(const SearchRequest(query: 'approved!'));
    expect(
      approved.matchesRequiredWebTerms(
        const MemeAsset(id: 'ko', title: '너클즈 승인 도장 짤', origin: 'web'),
      ),
      isTrue,
    );
    expect(
      plan.matchesRequiredWebTerms(
        const MemeAsset(
          id: 'en',
          title: 'on my way',
          origin: 'web',
          sourceUrl: 'https://arca.live/b/helldivers2/123',
        ),
      ),
      isTrue,
    );
    expect(
      plan.matchesRequiredWebTerms(
        const MemeAsset(id: 'wrong', title: '좋다 지금 간다 기다려라 포켓몬', origin: 'web'),
      ),
      isFalse,
    );
  });
  test('keeps local assets without original urls during merge', () {
    const seed = MemeAsset(
      id: 'seed',
      title: '좋다 지금 간다 기다려라',
      origin: 'seed',
      tags: [MemeTag(id: 'helldivers', label: '헬다이버즈')],
    );
    expect(
      ranking
          .mergeAndRank([
            [seed],
          ], plan)
          .single
          .id,
      'seed',
    );
  });
  test('fragment only URLs are deduplicated', () {
    const a = MemeAsset(
      id: 'a',
      title: 'a',
      origin: 'web',
      originalUrl: 'https://x.test/a.gif#first',
    );
    const b = MemeAsset(
      id: 'b',
      title: 'b',
      origin: 'web',
      originalUrl: 'https://x.test/a.gif#second',
    );
    expect(
      ranking.mergeAndRank([
        [a],
        [b],
      ], plan),
      hasLength(1),
    );
  });
  test('commercial result is demoted', () {
    const shop = MemeAsset(
      id: 'shop',
      title: '상품',
      origin: 'web',
      originalUrl: 'https://shopping.naver.com/a',
    );
    const meme = MemeAsset(
      id: 'meme',
      title: '헬다이버즈',
      origin: 'web',
      originalUrl: 'https://example.test/a',
    );
    expect(ranking.rank([shop, meme], plan).first.id, 'meme');
  });
  test('a verified unrelated GIF cannot outrank an exact reaction', () {
    final query = QueryPlanner(
      MemeCatalog.bundled,
    ).plan(const SearchRequest(query: 'this is fine', filter: MediaFilter.gif));
    const unrelated = MemeAsset(
      id: 'wrong',
      title: 'random dancing reaction meme',
      origin: 'web',
      format: 'GIF',
      motionVerified: true,
      originalProviderRank: 1,
    );
    const right = MemeAsset(
      id: 'right',
      title: 'this is fine dog reaction gif',
      origin: 'web',
      formatHint: 'GIF',
      originalProviderRank: 8,
    );
    expect(ranking.rank([unrelated, right], query).first.id, 'right');
  });
  test(
    'direct meme media outranks news, social coverage and generated imitations',
    () {
      final query = QueryPlanner(MemeCatalog.bundled)
          .plan(const SearchRequest(query: 'this is fine'));
      const direct = MemeAsset(
        id: 'direct',
        title: 'This Is Fine GIFs',
        origin: 'web',
        sourceUrl: 'https://tenor.com/search/this-is-fine-gifs',
        formatHint: 'GIF',
        originalProviderRank: 14,
      );
      const news = MemeAsset(
        id: 'news',
        title: 'Why This Is Fine Is the Meme This Year Deserves',
        origin: 'web',
        sourceUrl: 'https://www.nytimes.com/article',
        originalProviderRank: 1,
      );
      const social = MemeAsset(
        id: 'social',
        title: 'This Is Fine art exhibit dog in burning room',
        origin: 'web',
        sourceUrl: 'https://www.instagram.com/reel/test',
        originalProviderRank: 2,
      );
      const fake = MemeAsset(
        id: 'generated',
        title: 'This Is Fine dog in burning room',
        origin: 'web',
        sourceUrl: 'https://www.craiyon.com/image/test',
        originalProviderRank: 1,
      );
      expect(
        ranking.rank([news, social, fake, direct], query).first.id,
        'direct',
      );
    },
  );

  test(
    'scene words outrank a channel tag and query URL is not scene evidence',
    () {
      const right = MemeAsset(
        id: 'right',
        title: '좋다 지금 간다 기다려라 헬다이버즈',
        origin: 'web',
        originalProviderRank: 8,
      );
      const channel = MemeAsset(
        id: 'channel',
        title: '헬다이버즈 공략',
        origin: 'web',
        sourceUrl: 'https://example.test/post?q=좋다지금간다기다려라',
        originalProviderRank: 1,
      );
      expect(ranking.rank([channel, right], plan).first.id, 'right');
    },
  );
  test('a saved thumbnail does not mask the full original in search', () {
    const original = MemeAsset(
      id: 'online',
      title: 'reaction',
      origin: 'web',
      originalUrl: 'https://example.test/meme.gif',
      previewUrl: 'https://example.test/thumbnail.jpg',
    );
    final thumbnail = original.copyWith(
      id: 'saved',
      origin: 'library',
      isPreviewOnly: true,
      format: 'JPEG',
    );
    final result = ranking.mergeAndRank([
      [thumbnail],
      [original],
    ], plan);
    expect(result.map((item) => item.id), unorderedEquals(['online', 'saved']));
  });

  test('traced merge matches mergeAndRank and records every candidate', () {
    const hidden = MemeAsset(
      id: 'hidden',
      title: '숨김',
      origin: 'web',
      originalUrl: 'https://ilbe.com/x',
    );
    const shop = MemeAsset(
      id: 'shop',
      title: '상품',
      origin: 'web',
      originalUrl: 'https://shopping.naver.com/a',
    );
    const meme = MemeAsset(
      id: 'meme',
      title: '헬다이버즈',
      origin: 'web',
      originalUrl: 'https://example.test/a',
    );
    final duplicate = meme.copyWith(id: 'meme-dup', engines: ['other']);
    final groups = [
      [hidden, shop, meme],
      [duplicate],
    ];
    final plain = ranking.mergeAndRank(groups, plan);
    final traced = ranking.mergeAndRankTraced(groups, plan);
    expect(traced.assets.map((a) => a.id), plain.map((a) => a.id));
    expect(traced.assets.map((a) => a.id), isNot(contains('hidden')));

    expect(
      traced.events
          .where((e) => e.stage == CandidateTraceStage.hiddenSource)
          .map((e) => e.candidateKey),
      contains(RankingService.candidateKey(hidden)),
    );
    expect(
      traced.events
          .where((e) => e.stage == CandidateTraceStage.dedupedAway)
          .map((e) => e.candidateKey),
      contains(RankingService.candidateKey(meme)),
    );
    final ranked = traced.events.where(
      (e) => e.stage == CandidateTraceStage.ranked,
    );
    expect(ranked, isNotEmpty);
    for (final event in ranked) {
      expect(
        RankingService.candidateKey(traced.assets[event.position!]),
        event.candidateKey,
      );
    }
    expect(
      traced.events
          .where((e) => e.stage == CandidateTraceStage.collected)
          .map((e) => e.candidateKey),
      contains(RankingService.candidateKey(shop)),
    );
  });
}
