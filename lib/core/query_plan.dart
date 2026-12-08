import 'catalog.dart';
import 'meme_search_rules.dart';
import 'models.dart';
import 'retrieval_version.dart';

String compactMemeText(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'\s+'), '')
    .replaceAll('!', '')
    .replaceAll('?', '')
    .replaceFirst(RegExp(r'[~…．.！？，。〜～]+$'), '');

class QueryPlan {
  const QueryPlan({
    required this.original,
    required this.words,
    required this.rawTags,
    required this.tagTerms,
    required this.tagIds,
    required this.expandedAliases,
    required this.coreTerms,
    required this.contextTerms,
    required this.requiredContext,
    required this.providerQuery,
    required this.filter,
    required this.similar,
    this.learnedSceneTerms = const [],
    this.familyId,
    this.alternateNaverQuery,
    this.memeIntent,
    this.googleRecentDays,
    this.searchedAt,
    this.relaxedDialogue = false,
    this.literalNaverRetry = false,
  });

  final String original;
  final String words;
  final List<String> rawTags;
  final List<String> tagTerms;
  final List<String> tagIds;
  final List<String> expandedAliases;
  final List<String> coreTerms;
  final List<String> contextTerms;
  final List<String> requiredContext;
  final String providerQuery;
  final String? alternateNaverQuery;
  final MediaFilter filter;
  final bool similar;
  final List<String> learnedSceneTerms;
  final String? familyId;
  final MemeSearchIntent? memeIntent;
  final int? googleRecentDays;
  final DateTime? searchedAt;
  final bool relaxedDialogue;
  final bool literalNaverRetry;

  String get naverQuery => alternateNaverQuery ?? providerQuery;
  bool get isKorean => RegExp(r'[가-힣]').hasMatch(words);

  bool matchesRequiredTerm(String evidence, String term) {
    final normalized = compactMemeText(term);
    if (evidence.contains(normalized)) return true;
    for (final tag in MemeCatalog.bundled.tags.values) {
      final aliases = [tag.id, tag.label, ...tag.aliases];
      if (aliases.any((alias) => compactMemeText(alias) == normalized)) {
        return aliases.any(
          (alias) => evidence.contains(compactMemeText(alias)),
        );
      }
    }
    return false;
  }

  bool matchesLearnedScene(String text) {
    final required = learnedSceneTerms.length == 1 ? 1 : 2;
    return learnedSceneTerms.where(text.contains).take(required).length ==
        required;
  }

  bool matchesRelaxedWebResult(MemeAsset asset) {
    final value = compactMemeText(
      [
        asset.title,
        _decodedPath(asset.sourceUrl),
        _decodedPath(asset.originalUrl),
        ...asset.tags.map((tag) => tag.label),
      ].join(' '),
    );
    return [
      ...coreTerms,
      ...requiredContext,
      ...tagTerms,
    ].every((term) => matchesRequiredTerm(value, term));
  }

  bool matchesRequiredWebTerms(MemeAsset asset) {
    if (tagTerms.isEmpty && requiredContext.isEmpty) return true;
    final value = compactMemeText(
      [
        asset.title,
        _decodedPath(asset.sourceUrl),
        _decodedPath(asset.originalUrl),
        ...asset.tags.map((tag) => tag.label),
      ].join(' '),
    );
    return [
      ...tagTerms,
      ...requiredContext,
    ].every((term) => matchesRequiredTerm(value, term));
  }

  static String _decodedPath(String? url) {
    if (url == null) return '';
    try {
      return Uri.tryParse(url)?.pathSegments.join(' ') ?? '';
    } on FormatException {
      return '';
    }
  }
}

class QueryPlanner {
  const QueryPlanner(this.catalog);

  final MemeCatalog catalog;

  QueryPlan? retryDialogue(QueryPlan plan, {bool naverHadNoMatches = false}) {
    final intent = plan.memeIntent;
    if (intent == null || intent.profile != null) return null;
    final quotedAnchor = _quotedAnchor(plan.words);
    if (plan.googleRecentDays != null && quotedAnchor == null) return null;
    final anchor = intent.dialogueAnchor ?? quotedAnchor;
    if (anchor == null ||
        compactMemeText(anchor) == compactMemeText(plan.words)) {
      return null;
    }
    final additional = [
      ...plan.tagTerms,
      if (plan.tagIds.contains('arona')) '블루 아카이브',
    ];
    final literalNaverQuery = _providerQuery([
      plan.words,
      ...additional,
    ], plan.filter);
    final literalNaverRetry =
        naverHadNoMatches &&
        intent.isUnregisteredKoreanDialogue &&
        literalNaverQuery != plan.naverQuery;
    return QueryPlan(
      original: plan.original,
      words: plan.words,
      rawTags: plan.rawTags,
      tagTerms: plan.tagTerms,
      tagIds: plan.tagIds,
      expandedAliases: plan.expandedAliases,
      coreTerms: [compactMemeText(anchor)],
      contextTerms: plan.contextTerms,
      requiredContext: plan.requiredContext,
      providerQuery: _providerQuery([
        addDefaultMemeCue(anchor, koreanCue: '밈'),
        ...additional,
      ], plan.filter),
      alternateNaverQuery: literalNaverRetry
          ? literalNaverQuery
          : _providerQuery([
              addDefaultMemeCue(anchor),
              ...additional,
            ], plan.filter),
      filter: plan.filter,
      similar: plan.similar,
      memeIntent: plan.memeIntent,
      searchedAt: plan.searchedAt,
      relaxedDialogue: true,
      literalNaverRetry: literalNaverRetry,
    );
  }

  static String? _quotedAnchor(String phrase) {
    final quote = RegExp(r'''^(?:"(.+)"|'(.+)'|“(.+)”|‘(.+)’)$''')
        .firstMatch(phrase);
    if (quote == null) return null;
    final words = RegExp(r'[a-z0-9가-힣]{2,}', caseSensitive: false)
        .allMatches(quote.groups([1, 2, 3, 4]).whereType<String>().single)
        .map((match) => match.group(0)!)
        .toList();
    return words.length >= 3 ? words.skip(words.length - 2).join(' ') : null;
  }

  QueryPlan plan(
    SearchRequest request, {
    String? learnedScene,
    String? lookupQuery,
    DateTime? now,
  }) {
    final words = <String>[];
    final rawTags = <String>[];
    for (final token in request.fullQuery.split(RegExp(r'\s+'))) {
      if (token.startsWith('#') && token.length > 1) {
        rawTags.add(token.substring(1));
      } else if (token.isNotEmpty) {
        words.add(token);
      }
    }
    final searchedAt = now ?? DateTime.now();
    final phrase = learnedScene ?? lookupQuery ?? words.join(' ');
    final version = VersionRequest.parse(phrase);
    final normalized = compactMemeText(version.subject);
    final tagTerms = <String>[];
    final tagIds = <String>[];
    for (final raw in rawTags) {
      CatalogTag? match;
      for (final tag in catalog.tags.values) {
        if (tag.aliases.map(compactMemeText).contains(compactMemeText(raw))) {
          match = tag;
          break;
        }
      }
      if (match == null) {
        tagTerms.add(raw);
      } else {
        tagIds.add(match.id);
        tagTerms.add(match.label);
      }
    }
    MemeFamily? family;
    for (final candidate in catalog.families) {
      final aliases = [
        ...candidate.aliases,
        if (request.similar) ...candidate.similarAliases,
      ];
      if (normalized.isNotEmpty &&
          aliases.any((value) => compactMemeText(value) == normalized)) {
        family = candidate;
        break;
      }
    }
    final expanded = <String>[
      ...?family?.aliases,
      if (request.similar) ...?family?.similarAliases,
    ];
    final memeIntent =
        phrase.isNotEmpty &&
            (family == null || version.versions.isNotEmpty) &&
            learnedScene == null
        ? MemeSearchIntent.resolve(phrase, searchedAt)
        : null;
    final terms = <String>[
      if (phrase.isNotEmpty)
        (version.versions.isNotEmpty ? phrase : memeIntent?.googleQuery) ??
            (memeIntent == null || memeIntent.isUnregisteredKoreanDialogue
                ? phrase
                : addDefaultMemeCue(phrase, koreanCue: '밈')),
    ];
    final context = <String>[];
    final required = <String>[];
    if (family?.id == 'approved') {
      terms.addAll(['knuckles', 'stamp', 'gif', 'meme']);
      context.addAll(['knuckles', 'stamp']);
      required.add('knuckles');
    } else if (family?.id == 'mold-breaker') {
      terms.addAll(['짤', '디시콘', '아로나']);
      context.add('아로나');
    } else if (memeIntent == null && RegExp(r'[가-힣]').hasMatch(phrase)) {
      terms.add('짤');
    }
    terms.addAll(tagTerms);
    if (tagIds.contains('arona')) {
      terms.add('블루 아카이브');
      context.add('아로나');
    }
    if (tagIds.contains('helldivers')) {
      context.addAll(['헬다이버즈', 'helldivers']);
    }
    const generic = {
      'gif',
      'meme',
      'reaction',
      'image',
      'images',
      'the',
      'a',
      'an',
      '짤',
      '디시콘',
    };
    final english = RegExp(r'[a-z0-9]{3,}')
        .allMatches(version.subject.toLowerCase())
        .map((match) => match.group(0)!)
        .where((term) => !generic.contains(term));
    final korean = RegExp(r'[가-힣]').hasMatch(version.subject)
        ? [compactMemeText(version.subject)]
        : const <String>[];
    final learnedTerms = learnedScene == null
        ? const <String>[]
        : _unique(
            RegExp(r'[a-z0-9가-힣]{2,}')
                .allMatches(learnedScene.toLowerCase())
                .map((match) => match.group(0)!)
                .where((term) => !generic.contains(term)),
          );
    final naverBase =
        (version.versions.isNotEmpty
            ? addDefaultMemeCue(phrase)
            : memeIntent?.naverQuery) ??
        (memeIntent == null ? null : addDefaultMemeCue(phrase));
    final providerQuery = _providerQuery(terms, request.filter);
    final naverQuery = naverBase == null
        ? null
        : _providerQuery([naverBase, ...terms.skip(1)], request.filter);
    return QueryPlan(
      original: request.fullQuery,
      words: phrase,
      rawTags: List.unmodifiable(rawTags),
      tagTerms: _unique(tagTerms),
      tagIds: _unique(tagIds),
      expandedAliases: _unique(expanded),
      coreTerms: learnedTerms.isEmpty ? [...korean, ...english] : learnedTerms,
      contextTerms: _unique(context),
      requiredContext: _unique(required),
      providerQuery: providerQuery,
      alternateNaverQuery: naverQuery,
      filter: request.filter,
      similar: request.similar,
      learnedSceneTerms: learnedTerms,
      familyId: family?.id,
      memeIntent: memeIntent,
      searchedAt: searchedAt,
      // Names also identify classic character/community memes. An implicit
      // recent window would hide their original scenes and templates.
      googleRecentDays: version.period == RetrievalPeriod.recent ? 30 : null,
    );
  }

  static String _providerQuery(List<String> terms, MediaFilter filter) {
    var query = _unique(terms).join(' ');
    if (filter == MediaFilter.gif && !compactMemeText(query).contains('gif')) {
      query = query.isEmpty ? 'gif' : '$query gif';
    }
    return query.length > 400 ? query.substring(0, 400) : query;
  }

  static List<String> _unique(Iterable<String> values) =>
      values.where((value) => value.isNotEmpty).fold(<String>[], (all, value) {
        if (!all.contains(value)) all.add(value);
        return all;
      });
}
