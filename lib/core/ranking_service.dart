// ignore_for_file: curly_braces_in_flow_control_structures, prefer_collection_literals

import 'meme_source_policy.dart';
import 'models.dart';
import 'query_plan.dart';
import 'search_trace.dart';
import 'retrieval_version.dart';

class RankingService {
  const RankingService();

  static const maxProbes = 12;

  List<MemeAsset> mergeAndRank(List<List<MemeAsset>> groups, QueryPlan plan) =>
      _mergeAndRank(groups, plan, events: null);

  /// Same merge and rank as [mergeAndRank], but also records each
  /// candidate's lineage: collection, hidden-source rejection, dedup loss,
  /// and final ranked position. Diagnostics only; the returned assets are
  /// identical to what [mergeAndRank] would produce for the same input.
  RankedTrace mergeAndRankTraced(List<List<MemeAsset>> groups, QueryPlan plan) {
    final events = <CandidateTraceEvent>[];
    final assets = _mergeAndRank(groups, plan, events: events);
    for (var i = 0; i < assets.length; i++) {
      final asset = assets[i];
      events.add(
        CandidateTraceEvent(
          candidateKey: candidateKey(asset),
          engine: asset.primaryEngine,
          stage: CandidateTraceStage.ranked,
          position: i,
        ),
      );
    }
    return RankedTrace(assets: assets, events: List.unmodifiable(events));
  }

  List<MemeAsset> _mergeAndRank(
    List<List<MemeAsset>> groups,
    QueryPlan plan, {
    required List<CandidateTraceEvent>? events,
  }) {
    final merged = <String, MemeAsset>{};
    final hidden = <String>{};
    for (final group in groups) {
      for (final candidate in group) {
        final key = candidateKey(candidate);
        events?.add(
          CandidateTraceEvent(
            candidateKey: key,
            engine: candidate.primaryEngine.isEmpty
                ? (candidate.isWeb ? 'web' : 'local')
                : candidate.primaryEngine,
            stage: CandidateTraceStage.collected,
            title: sanitizeTraceText(candidate.title),
          ),
        );
        if (hasHiddenMemeSource(candidate)) {
          hidden.add(key);
          merged.remove(key);
          events?.add(
            CandidateTraceEvent(
              candidateKey: key,
              engine: candidate.primaryEngine,
              stage: CandidateTraceStage.hiddenSource,
              reason: 'hidden-source',
            ),
          );
        }
        if (hidden.contains(key)) continue;
        final existing = merged[key];
        if (existing == null) {
          merged[key] = candidate;
          continue;
        }
        final ranks = {...existing.providerRanks};
        candidate.providerRanks.forEach((engine, rank) {
          ranks[engine] = ranks.containsKey(engine)
              ? (ranks[engine]! < rank ? ranks[engine]! : rank)
              : rank;
        });
        final engines = [
          ...existing.engines,
          ...candidate.engines,
        ].toSet().toList();
        final winner = cheapScore(candidate, plan) > cheapScore(existing, plan)
            ? candidate
            : existing;
        final loser = identical(winner, candidate) ? existing : candidate;
        events?.add(
          CandidateTraceEvent(
            candidateKey: candidateKey(loser),
            engine: loser.primaryEngine,
            stage: CandidateTraceStage.dedupedAway,
            reason: 'merged-into-same-url',
          ),
        );
        merged[key] = winner.copyWith(engines: engines, providerRanks: ranks);
      }
    }
    return rank(merged.values.toList(), plan);
  }

  /// The dedup/trace identity used throughout ranking and diagnostics: the
  /// canonical original (or preview-only) URL, or a local id when neither
  /// candidate has one.
  static String candidateKey(MemeAsset candidate) {
    final url = candidate.isPreviewOnly
        ? candidate.previewUrl
        : candidate.originalUrl;
    final address = canonicalOriginalUrl(url ?? '');
    return address.isEmpty ? 'local:${candidate.id}' : address;
  }

  List<MemeAsset> rank(List<MemeAsset> candidates, QueryPlan plan) {
    final scored = candidates
        .map((asset) => asset.copyWith(rankingScore: cheapScore(asset, plan)))
        .toList(growable: false);
    scored.sort(_stableCompare);
    // For an ambiguous request, give a comparably relevant second form a
    // place in the first row when all three would otherwise repeat one form.
    final intent = plan.memeIntent;
    if (scored.length > 3 &&
        intent != null &&
        intent.likelyCategories.length > 1 &&
        plan.googleRecentDays == null &&
        plan.familyId == null) {
      final form = VersionRequest.observed(scored.first.title);
      if (form != null &&
          scored
              .take(3)
              .every(
                (a) => a.isWeb && VersionRequest.observed(a.title) == form,
              )) {
        final third = scored[2];
        final alternative = scored.indexWhere((a) {
          final other = VersionRequest.observed(a.title);
          return a.isWeb &&
              other != null &&
              other != form &&
              intent.candidateScore(a) >= 35 &&
              !_commercial(a) &&
              a.rankingScore >= third.rankingScore - 18;
        }, 3);
        if (alternative >= 0) {
          final candidate = scored[alternative];
          for (var i = alternative; i > 2; i--) {
            scored[i] = scored[i - 1];
          }
          scored[2] = candidate;
        }
      }
    }
    if (plan.googleRecentDays == null ||
        scored.length < 4 ||
        !scored
            .take(3)
            .every((asset) => _fromGoogle(asset) && !_fromNaver(asset))) {
      return scored;
    }

    final evergreenIndex = scored.indexWhere(
      (asset) =>
          asset.isWeb &&
          _fromNaver(asset) &&
          !_commercial(asset) &&
          (plan.memeIntent?.candidateScore(asset) ?? 0) >= 35,
      3,
    );
    if (evergreenIndex < 0) return scored;

    // Keep an all-time candidate visible when the recent Google results
    // would otherwise fill the first row. User feedback still applies later.
    final hasDatedMeme = scored
        .take(3)
        .any(
          (asset) =>
              (plan.memeIntent?.candidateScore(asset) ?? 0) >= 35 &&
              _hasRecentSourceDate(asset.sourceUrl, plan),
        );
    final balanced = scored.toList();
    final evergreen = balanced.removeAt(evergreenIndex);
    balanced.insert(hasDatedMeme ? 2 : 0, evergreen);
    return balanced;
  }

  List<MemeAsset> probeTargets(List<MemeAsset> candidates) {
    final groups = <String, List<MemeAsset>>{};
    for (final candidate in candidates) {
      final key = candidate.primaryEngine.isEmpty
          ? 'unknown'
          : candidate.primaryEngine;
      (groups[key] ??= []).add(candidate);
    }
    for (final group in groups.values) {
      group.sort(_stableCompare);
    }
    final result = <MemeAsset>[];
    final engines = groups.keys.toList()..sort();
    while (result.length < maxProbes &&
        groups.values.any((group) => group.isNotEmpty)) {
      for (final engine in engines) {
        final group = groups[engine]!;
        if (group.isNotEmpty && result.length < maxProbes)
          result.add(group.removeAt(0));
      }
    }
    return result;
  }

  num cheapScore(MemeAsset asset, QueryPlan plan) {
    final text = _compact(
      '${asset.title} ${_path(asset.sourceUrl)} ${_path(asset.originalUrl)}',
    );
    final core = plan.coreTerms
        .map(_compact)
        .where((value) => value.isNotEmpty);
    final tags = plan.tagTerms.map(_compact).where((value) => value.isNotEmpty);
    final context = plan.contextTerms
        .map(_compact)
        .where((value) => value.isNotEmpty);
    final knownWebSubject = asset.isWeb && plan.memeIntent?.profile != null;
    var score = knownWebSubject
        ? 0
        : core.where((value) => text.contains(value)).length * 18;
    score += tags.where((value) => text.contains(value)).length * 10;
    score += context.where((value) => text.contains(value)).length * 7;
    final memeEvidence = plan.memeIntent?.candidateScore(asset) ?? 0;
    score += memeEvidence;
    if (asset.isWeb) {
      if (asset.title.length > 160) score -= 30;
      // Preserve the search engine's image relevance when a community post has
      // an uninformative title. Transport, file format and source alone must
      // never turn an unrelated image into a stronger subject match.
      score += (24 / (1 + asset.originalProviderRank / 4)).round();
      if (plan.familyId != null) {
        final exact =
            core.any(text.contains) ||
            switch (plan.familyId) {
              'approved' => const [
                'approved',
                'approve',
                '승인',
                '도장',
                'stamp',
              ].any(text.contains),
              'coming' => const [
                '지금간다기다려라',
                '좋다지금간다',
                '간다기다려라',
              ].any(text.contains),
              'mold-breaker' => const [
                '틀깨기',
                '틀깨는',
                'moldbreaker',
              ].any(text.contains),
              _ => false,
            };
        if (exact) score += 65;
      }
    }
    if (_fromGoogle(asset) &&
        memeEvidence >= 35 &&
        _hasRecentSourceDate(asset.sourceUrl, plan)) {
      score += 25;
    }
    if ((asset.formatHint ?? '').toUpperCase() == 'GIF' ||
        (asset.originalUrl ?? '')
            .toLowerCase()
            .split('?')
            .first
            .endsWith('.gif'))
      score += 5;
    if (_commercial(asset)) score -= 250;
    if (asset.visualScore != null)
      score += 220 + (asset.visualScore! * 100).round();
    if (plan.filter == MediaFilter.gif) {
      if (asset.motionVerified)
        score += memeEvidence < 0 ? 8 : 60;
      else if (asset.inspectionStatus == 'static')
        score -= 75;
      else if (asset.inspectionStatus == 'unavailable')
        score -= 35;
    }
    return score;
  }

  static bool _fromGoogle(MemeAsset asset) =>
      asset.isWeb && asset.providerRanks.containsKey('google');

  static bool _fromNaver(MemeAsset asset) =>
      asset.isWeb && asset.providerRanks.containsKey('naver');

  static bool _hasRecentSourceDate(String? url, QueryPlan plan) {
    final days = plan.googleRecentDays;
    final searchedAt = plan.searchedAt;
    if (days == null || searchedAt == null) return false;
    final uri = Uri.tryParse(url ?? '');
    if (uri == null || !uri.hasAuthority) return false;
    final date = _publicationDate(uri);
    return date != null &&
        !date.isBefore(searchedAt.subtract(Duration(days: days))) &&
        !date.isAfter(searchedAt);
  }

  static DateTime? _publicationDate(Uri uri) {
    if (const {
      'x.com',
      'www.x.com',
      'twitter.com',
      'www.twitter.com',
    }.contains(uri.host)) {
      final token = _postId.firstMatch(uri.path)?.group(1);
      final id = token == null ? null : BigInt.tryParse(token);
      if (id != null) {
        // X post identifiers reserve the upper bits for milliseconds.
        return DateTime.fromMillisecondsSinceEpoch(
          (id >> 22).toInt() + 1288834974657,
          isUtc: true,
        );
      }
    }

    final match = _datedPath.firstMatch(uri.path);
    if (match == null) return null;
    final day = '${match[1]}-${match[3]}-${match[4]}';
    final parsed = DateTime.tryParse("${day}T00:00:00Z");
    return parsed != null && parsed.toIso8601String().startsWith(day)
        ? parsed
        : null;
  }

  static final _postId = RegExp(r'/status/(\d{16,19})(?:/|$)');
  static final _datedPath = RegExp(
    r'/((?:19|20)\d{2})([-/])(\d{2})\2(\d{2})(?:/|-|$)',
  );

  static String canonicalOriginalUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
    return uri
        .replace(scheme: uri.scheme.toLowerCase(), host: uri.host.toLowerCase())
        .removeFragment()
        .toString();
  }

  static int _stableCompare(MemeAsset left, MemeAsset right) {
    final score = right.rankingScore.compareTo(left.rankingScore);
    if (score != 0) return score;
    final rank = left.originalProviderRank.compareTo(
      right.originalProviderRank,
    );
    if (rank != 0) return rank;
    final engine = left.primaryEngine.compareTo(right.primaryEngine);
    if (engine != 0) return engine;
    return (left.originalUrl ?? '').compareTo(right.originalUrl ?? '');
  }

  static String _compact(String value) => compactMemeText(value);

  static String _path(String? value) {
    try {
      return Uri.tryParse(value ?? '')?.pathSegments.join(' ') ?? '';
    } on FormatException {
      return '';
    }
  }

  static bool _commercial(MemeAsset asset) {
    const hosts = [
      'shopping.naver.com',
      'smartstore.naver.com',
      'amazon.com',
      'ebay.com',
      'etsy.com',
      'aliexpress.com',
      'taobao.com',
      'bookshop.org',
      'yes24.com',
      'aladin.co.kr',
      'kyobobook.co.kr',
      'redbubble.com',
      'gettyimages.com',
      'scholastic.com',
      'scholasticstore.com',
      'displate.com',
      'craiyon.com',
    ];
    const terms = ['상품', '도서', '서적', '가격', '쇼핑', '굿즈'];
    final urls = [asset.sourceUrl, asset.originalUrl].whereType<String>();
    for (final url in urls) {
      final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
      if (hosts.any((domain) => host == domain || host.endsWith('.$domain')))
        return true;
    }
    final text =
        '${asset.title} ${asset.sourceUrl ?? ''} ${asset.originalUrl ?? ''}'
            .toLowerCase();
    return terms.any(text.contains) ||
        RegExp(
          r'\b(products?|merch(?:andise)?|kindle|isbn|hardcover|paperback|books?|bookstore)\b',
        ).hasMatch(text);
  }
}

/// The ranked assets alongside the full candidate lineage that produced them.
class RankedTrace {
  const RankedTrace({required this.assets, required this.events});
  final List<MemeAsset> assets;
  final List<CandidateTraceEvent> events;
}
