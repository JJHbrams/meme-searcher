import 'meme_search_profiles.dart';
import 'models.dart';
import 'retrieval_version.dart';

/// The five search-expectation categories from the retrieval policy report:
/// original scene, representative template, parody/challenge, catchphrase or
/// reaction, and person/work/issue. Evidence-derived, never stored data.
enum MemeIntentCategory {
  originalScene,
  representativeTemplate,
  parodyChallenge,
  catchphraseReaction,
  personWorkIssue,
}

final _separators = RegExp(r"""[\s\-_/.,~…!?():;'"#&+@\[\]{}|%–—’·]+""");
final _memeSuffix = RegExp(r'(?: (?:meme|memes|gif|reaction|짤|밈|움짤|짤방))+$');
final _joinedKoreanSuffix = RegExp(r'(?:움짤|짤방|밈|짤)$');
final _koreanText = RegExp(r'[가-힣]');
final _englishWord = RegExp(r'^[a-z0-9]+$');

String _tokens(String value) =>
    value.toLowerCase().replaceAll(_separators, ' ').trim();

String _key(String value) => _tokens(value).replaceAll(' ', '');

final _profilesByAlias = {
  for (final profile in memeSearchProfiles)
    for (final alias in profile.aliases) _key(alias): profile,
};

class MemeSearchIntent {
  MemeSearchIntent._(this.profile, this.trend, this.subject, this.requested);

  factory MemeSearchIntent.resolve(String input, DateTime date) {
    final requested = VersionRequest.parse(input);
    final subject = _tokens(requested.subject).replaceFirst(_memeSuffix, '');
    final key = subject.replaceAll(' ', '');
    final profile =
        _profilesByAlias[key] ??
        _profilesByAlias[key.replaceFirst(_joinedKoreanSuffix, '')];
    final trend = profile?.trend;
    final today = DateTime(date.year, date.month, date.day);
    return MemeSearchIntent._(
      profile,
      trend != null &&
              !today.isBefore(DateTime.parse(trend.since)) &&
              !today.isAfter(DateTime.parse(trend.through))
          ? trend
          : null,
      subject,
      requested,
    );
  }

  final MemeSearchProfile? profile;
  final MemeSearchTrend? trend;
  final String subject;
  final VersionRequest requested;

  String? get googleQuery => trend?.query ?? profile?.query;
  String? get naverQuery => profile?.koreanQuery ?? profile?.query;

  bool get isUnregisteredKoreanDialogue {
    if (profile != null || !_koreanDialogueText.hasMatch(subject)) return false;
    final words = subject.split(' ');
    final last = words.last;
    return words.length <= 8 &&
        (words.any(
              (word) =>
                  word.length >= 3 && _koreanDialogueEnding.hasMatch(word),
            ) ||
            (last.length >= 3 && last.endsWith('야')) ||
            (words.length >= 3 &&
                _shortCommands.contains(last) &&
                words
                    .take(words.length - 1)
                    .any((word) => word.length >= 2 && word.endsWith('고'))));
  }

  bool looksLikeUnregisteredName(String input) {
    if (profile != null) return false;
    final parts = subject.split(' ');
    final joined = parts.join();
    if (_koreanName.hasMatch(joined) && !_koreanNonNames.contains(joined)) {
      return true;
    }
    return !parts.any(_nonNameWords.contains) &&
        (_latinName.hasMatch(subject) || _mononym.hasMatch(input.trim()));
  }

  bool matchesKnownSubject(String value) => _matchesProfile(_tokens(value));

  bool acceptsNaver(MemeAsset asset) => profile == null
      ? _matchesInput(_evidence(asset))
      : _matchesProfile(_evidence(asset));

  bool matchesExactDialogue(MemeAsset asset) =>
      isUnregisteredKoreanDialogue && _contains(_evidence(asset), subject);

  bool get prefersOriginalScenes => requested.versions.isEmpty
      ? isUnregisteredKoreanDialogue &&
            !_derivativeDialogueTitle.hasMatch(subject)
      : requested.versions.length == 1 &&
            requested.versions.contains(RetrievalVersion.scene);

  /// The intent categories this query most likely falls under, most likely
  /// first. A second entry is kept only when the input is genuinely
  /// ambiguous between two of the five expectation types, so ranking and
  /// diagnostics can retain that evidence instead of forcing one guess.
  List<MemeIntentCategory> get likelyCategories {
    if (requested.versions.isNotEmpty) {
      return requested.versions
          .map(
            (value) => switch (value) {
              RetrievalVersion.scene => MemeIntentCategory.originalScene,
              RetrievalVersion.template =>
                MemeIntentCategory.representativeTemplate,
              RetrievalVersion.remix => MemeIntentCategory.parodyChallenge,
              RetrievalVersion.reaction =>
                MemeIntentCategory.catchphraseReaction,
            },
          )
          .toList();
    }
    if (isUnregisteredKoreanDialogue) {
      return prefersOriginalScenes
          ? const [MemeIntentCategory.originalScene]
          : const [
              MemeIntentCategory.parodyChallenge,
              MemeIntentCategory.catchphraseReaction,
            ];
    }
    if (trend != null) {
      return const [
        MemeIntentCategory.personWorkIssue,
        MemeIntentCategory.parodyChallenge,
      ];
    }
    if (profile != null) {
      return const [
        MemeIntentCategory.representativeTemplate,
        MemeIntentCategory.originalScene,
      ];
    }
    if (subject.isNotEmpty && looksLikeUnregisteredName(subject)) {
      return const [MemeIntentCategory.personWorkIssue];
    }
    return const [
      MemeIntentCategory.catchphraseReaction,
      MemeIntentCategory.representativeTemplate,
    ];
  }

  bool hasOriginalSceneEvidence(MemeAsset asset) =>
      prefersOriginalScenes && (_dialogueSceneScore(asset) ?? 0) >= 75;

  String? get dialogueAnchor {
    if (!isUnregisteredKoreanDialogue) return null;
    final words = subject.split(' ');
    final tailStart = words.length - (words.last.length == 1 ? 2 : 1);
    if (tailStart == 0) return null;
    final tail = words.skip(tailStart).join(' ');
    return words.skip(tailStart).join().length >= 3 ? tail : null;
  }

  bool acceptsDialogueFallback(MemeAsset asset) {
    final tail = dialogueAnchor;
    if (tail == null) return false;
    final words = subject.split(' ');
    final title = _tokens(asset.title);
    if (!_contains(title, tail)) return false;
    return words
            .take(words.length - tail.split(' ').length)
            .any((word) => word.length >= 3 && _contains(title, word)) ||
        _koreanMemeTitleCue.hasMatch(title);
  }

  bool _matchesProfile(String text) {
    final known = profile;
    return known != null &&
        known.anchors.any((anchor) => _contains(text, anchor));
  }

  int candidateScore(MemeAsset asset) {
    if (!asset.isWeb || subject.isEmpty) return 0;
    final text = _evidence(asset);
    final shortVideo = _hostMatches(asset.sourceUrl, _shortVideoHosts);
    final related = profile == null
        ? _matchesInput(text) || acceptsDialogueFallback(asset)
        : _matchesProfile(text);
    if (!related) return shortVideo ? -105 : -58;

    final memeSource = _isMemeSource(asset.sourceUrl);
    final versionScore = requested.evidence(
      asset.title,
      memeHost: memeSource,
      moving: asset.isGif,
    );
    if (prefersOriginalScenes) {
      final originScore = _dialogueSceneScore(asset);
      if (originScore != null) return originScore + versionScore;
    }

    final generalCue =
        _memeCues.any((cue) => _contains(text, cue)) ||
        _koreanMemeTitleCue.hasMatch(_tokens(asset.title));
    final scene = profile?.cues.any((cue) => _contains(text, cue)) ?? false;
    final current = trend?.cues.any((cue) => _contains(text, cue)) ?? false;
    final coverage =
        _hostMatches(asset.sourceUrl, _newsHosts) ||
        (!memeSource &&
            (_reportingCues.any((cue) => _contains(text, cue)) ||
                _reportingTitle.hasMatch(_tokens(asset.title))));
    if (coverage) return (scene || generalCue ? 14 : -30) + versionScore;
    if (current && (generalCue || memeSource || scene)) {
      return 105 + versionScore;
    }
    if (shortVideo)
      return (scene
              ? 20
              : generalCue
              ? 0
              : -24) +
          versionScore;
    if (memeSource)
      return (scene
              ? 90
              : generalCue
              ? 70
              : 55) +
          versionScore;
    if (scene) return 75 + versionScore;
    if (generalCue) return 48 + versionScore;
    if (_portraitCues.any((cue) => _contains(text, cue))) return -45;
    if (shortVideo) return -24 + versionScore;
    return 5 + versionScore;
  }

  static int? _dialogueSceneScore(MemeAsset asset) {
    final title = _tokens(asset.title);
    // Titles describe the hosting page, so even strong source cues are
    // evidence for ranking, not confirmation that the image is a frame.
    if (_derivativeDialogueTitle.hasMatch(title)) return -55;
    if (_originalDialogueTitle.hasMatch(title)) return 90;
    if (_hostMatches(asset.sourceUrl, _officialSceneHosts)) return 82;
    if (_sceneDialogueTitle.hasMatch(title)) return 75;
    if (_referencedDialogueImage.hasMatch(title)) return 15;
    return null;
  }

  bool _matchesInput(String text) {
    if (_contains(text, subject)) return true;
    final words = subject
        .split(' ')
        .where((word) => word.length > 1 && !_stopWords.contains(word))
        .toSet();
    if (words.length < 3) return false;
    return words.where((word) => _contains(text, word)).take(2).length == 2;
  }

  static String _evidence(MemeAsset asset) {
    // The provider's real metadata is evidence. The submitted query and its
    // generated aliases merely describe how the result was found.
    final paths = [
      asset.sourceUrl,
      asset.originalUrl,
    ].map((value) => _pathSegments(value).join(' '));
    return _tokens([asset.title, ...paths].join(' '));
  }

  static bool _contains(String text, String phrase) {
    final term = _tokens(phrase);
    if (term.isEmpty) return false;
    if (_koreanText.hasMatch(term)) {
      return text.replaceAll(' ', '').contains(term.replaceAll(' ', ''));
    }
    final words = term.split(' ');
    if (words.every(_englishWord.hasMatch)) {
      return ' $text '.contains(' $term ');
    }
    return text.contains(term);
  }

  static bool _hostMatches(String? url, Set<String> domains) {
    final host = url == null ? '' : Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return domains.any((domain) => host == domain || host.endsWith('.$domain'));
  }

  static bool _isMemeSource(String? url) {
    if (_hostMatches(url, _memeHosts)) return true;
    if (!_hostMatches(url, const {'reddit.com'})) return false;
    final path = _pathSegments(url);
    return path.length >= 2 &&
        path.first == 'r' &&
        const {
          'memes',
          'memevideos',
          'dankmemes',
          'gamingmemes',
        }.contains(path[1].toLowerCase());
  }

  static List<String> _pathSegments(String? url) {
    if (url == null) return const [];
    try {
      return Uri.tryParse(url)?.pathSegments ?? const [];
    } on FormatException {
      return const [];
    }
  }

  static const _shortVideoHosts = {'tiktok.com', 'instagram.com'};
  static const _memeHosts = {
    'jjalbang.today',
    'jjalbot.com',
    'dccon.dcinside.com',
    'tenor.com',
    'giphy.com',
    'imgflip.com',
    'knowyourmeme.com',
  };
  static const _newsHosts = {
    'khan.co.kr',
    'nytimes.com',
    'theatlantic.com',
    'vox.com',
    'yna.co.kr',
    'hani.co.kr',
    'chosun.com',
    'hankyung.com',
    'topstarnews.net',
    'news.naver.com',
    'news.daum.net',
    'apnews.com',
    'reuters.com',
    'bbc.com',
    'bbc.co.uk',
    'nvidianews.nvidia.com',
  };
  static const _reportingCues = [
    'meme roundup',
    'memes go viral',
    'meme wave',
    'meme explained',
    'caption explained',
    'memes ideas',
    '뜻과 유래',
    '밈의 유래',
    '활약 예고',
    '밈 확산',
    '밈 폭발',
    '밈 쏟아',
    '패러디 게시물',
    '패러디 모음',
    '패러디 총 모음',
  ];
  static final _reportingTitle = RegExp(
    r'근황|뜻과 ?유래|밈의 ?유래|외치는 ?이유|신문|뉴스|meme analysis|meme history|art exhibit|anniversary',
  );
  static const _memeCues = [
    'meme',
    'memes',
    'parody',
    'ai parody',
    'satire',
    'reaction gif',
    'shitpost',
    'edit',
    'reenactment',
    'brainrot',
    '패러디',
    '합성',
    '리액션',
    '밈',
    '움짤',
    '짤방',
    '풍자',
    '드립',
    '디시콘',
  ];
  static const _portraitCues = [
    'headshot',
    'portrait',
    'profile photo',
    'profile picture',
    'biography',
    'press release',
    'interview',
    'keynote',
    'official photo',
    '프로필',
    '인물 사진',
    '보도자료',
    '인터뷰',
    '기자회견',
    '공식 사진',
  ];
  static final _koreanName = RegExp(
    r'^(?:[김이박최정강조윤장임한오서신권황안송전홍유고문양손배백허남심노하곽성차주우구민류나진지엄채원천방공현변염여추][가-힣]{2}|(?:남궁|황보|제갈|선우|독고|서문)[가-힣]{2})$',
  );
  static final _koreanDialogueText = RegExp(r'^[가-힣]+(?: [가-힣]+)+$');
  static final _koreanDialogueEnding = RegExp(
    r'(?:이야|거야|[았었였했됐줬갔왔]어|없어|있어|잖아|할까|해요|했지|했냐|나요|하지마|가자|하자|세요|겠다|갈게|간다|줘|라니|구나|인가|거든|할래|맞아)$',
  );
  static const _shortCommands = {'가', '와', '해', '봐', '줘'};
  static final _derivativeDialogueTitle = RegExp(
    r'패러디|팬 ?아트|팬 ?메이드|일러스트|합성|그림일기|코스프레|성대 ?모사|재연|따라 ?하기|ai ?생성',
  );
  static final _originalDialogueTitle = RegExp(
    r'(?:^| )(?:원본(?: ?(?:영상|장면|대사|짤))?|무편집|본편 ?캡처)(?: |$)',
  );
  static final _sceneDialogueTitle = RegExp(
    r'명장면|장면 ?캡처|스틸 ?컷|본편 ?클립|공식 ?클립|인게임 ?화면|게임 ?화면',
  );
  static final _referencedDialogueImage = RegExp(
    r'(?:^| )대충 .{2,60}(?:짤|밈)(?: |$)',
  );
  static const _officialSceneHosts = {
    'allvod.sbs.co.kr',
    'programs.sbs.co.kr',
    'playvod.imbc.com',
    'program.imbc.com',
    'program.kbs.co.kr',
    'vod.kbs.co.kr',
    'vod.jtbc.co.kr',
    'tvn.cjenm.com',
  };
  static final _koreanMemeTitleCue = RegExp(
    r'(?:^| )[가-힣]*(?:움짤|짤방|짤|밈)(?: |$)',
  );
  static const _koreanNonNames = {'고양이', '강아지', '고구마', '이장면', '정색함'};
  static final _latinName = RegExp(
    r'^[a-zà-öø-ÿ]{2,}(?: [a-zà-öø-ÿ]{2,}){1,2}$',
  );
  static final _mononym = RegExp(r'^[A-ZÀ-ÖØ-Þ][a-zà-öø-ÿ]{3,19}$');
  static const _nonNameWords = {
    'an',
    'the',
    'my',
    'your',
    'our',
    'this',
    'that',
    'before',
    'after',
    'of',
    'from',
    'with',
    'and',
    'is',
    'in',
    'on',
    'how',
    'when',
    'why',
    'meme',
    'memes',
    'reaction',
    'video',
    'clip',
    'scene',
    'gif',
    'image',
    'screenshot',
    'parody',
    'template',
    'funny',
    'cute',
    'excited',
    'sad',
    'cat',
    'dog',
    'cry',
    'crying',
    'laugh',
    'laughing',
    'dance',
    'dancing',
    'interview',
    'portrait',
    'headshot',
    'fail',
    'fails',
    'gaming',
    'classic',
    'old',
    'original',
    'retro',
    'throwback',
  };
  static const _stopWords = {
    'the',
    'and',
    'for',
    'from',
    'with',
    'this',
    'meme',
    'gif',
    '짤',
    '밈',
  };
}

String addDefaultMemeCue(String phrase, {String koreanCue = '짤'}) {
  final words = _tokens(phrase).split(' ');
  if (phrase.isEmpty ||
      words.any(
        const {'meme', 'memes', 'parody', '짤', '밈', '짤방', '움짤', '패러디'}.contains,
      ) ||
      _joinedKoreanSuffix.hasMatch(phrase)) {
    return phrase;
  }
  if (_koreanText.hasMatch(phrase)) return '$phrase $koreanCue';
  return words.any(_englishWord.hasMatch) ? '$phrase meme' : phrase;
}
