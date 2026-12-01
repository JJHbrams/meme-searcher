/// A version named explicitly in a query, independent of its subject.
enum RetrievalVersion { scene, template, remix, reaction }

enum RetrievalPeriod { recent, classic }

class VersionRequest {
  const VersionRequest(this.subject, this.versions, [this.period]);

  final String subject;
  final Set<RetrievalVersion> versions;
  final RetrievalPeriod? period;

  static final _modifiers = <RetrievalVersion, RegExp>{
    RetrievalVersion.scene: RegExp(r'^(?:원본|원작|본편|original|originals)$'),
    RetrievalVersion.template: RegExp(r'^(?:템플릿|탬플릿|template|templates|무자막)$'),
    RetrievalVersion.remix: RegExp(
      r'^(?:패러디|챌린지|챌린지버전|리믹스|합성|parod(?:y|ies)|remix(?:es)?|challenge|redraw)$',
    ),
    RetrievalVersion.reaction: RegExp(r'^(?:리액션|움짤|반응짤|reaction|reactions)$'),
  };

  factory VersionRequest.parse(String input) {
    final subjectWords = <String>[];
    final versions = <RetrievalVersion>{};
    final periods = <RetrievalPeriod>{};
    for (final word in input.trim().split(RegExp(r'\s+'))) {
      final normalized = word.toLowerCase().replaceAll(
        RegExp(r'^[.,!?~]+|[.,!?~]+$'),
        '',
      );
      if (const {'요즘', '최근', '최신', 'trending', 'recent'}.contains(normalized)) {
        periods.add(RetrievalPeriod.recent);
        continue;
      }
      if (const {'고전', 'classic', 'evergreen'}.contains(normalized)) {
        periods.add(RetrievalPeriod.classic);
        continue;
      }
      final matches = _modifiers.entries.where(
        (entry) => entry.value.hasMatch(normalized),
      );
      if (matches.isEmpty) {
        subjectWords.add(word);
      } else {
        versions.add(matches.first.key);
      }
    }
    if (subjectWords.isEmpty) return VersionRequest(input, const {});
    return VersionRequest(
      subjectWords.join(' '),
      versions,
      periods.length == 1 ? periods.single : null,
    );
  }

  static final _scene = RegExp(
    r'원본|원작|본편|방송분|명장면|방송장면|공식.{0,4}클립|장면.{0,3}캡처|\b(?:original|scene|footage|screencap|clip)\b',
  );
  static final _template = RegExp(
    r'템플릿|무자막|빈.{0,2}양식|\b(?:templates?|blank|image macro|meme generator)\b',
  );
  static final _remix = RegExp(
    r'패러디|챌린지|리믹스|팬아트|합성|재연|따라.{0,2}(?:해|하)|\b(?:parod(?:y|ies)|challenge|remix|redraw|reenactment|cosplay|cover)\b',
  );
  static final _reaction = RegExp(r'움짤|반응짤|리액션|\b(?:reactions?|gifs?)\b');

  static RetrievalVersion? observed(String title) {
    final text = title.toLowerCase();
    if (_remix.hasMatch(text)) return RetrievalVersion.remix;
    if (_template.hasMatch(text)) return RetrievalVersion.template;
    if (_scene.hasMatch(text)) return RetrievalVersion.scene;
    if (_reaction.hasMatch(text)) return RetrievalVersion.reaction;
    return null;
  }

  /// Called only after an independent subject match. A contradiction matters
  /// only for a specific request, and ambiguous versions retain both branches.
  int evidence(String title, {required bool memeHost, required bool moving}) {
    if (versions.isEmpty) return 0;
    final text = title.toLowerCase();
    final remix = _remix.hasMatch(text);
    final template = _template.hasMatch(text);
    final supports = versions.any(
      (version) => switch (version) {
        RetrievalVersion.scene => _scene.hasMatch(text),
        RetrievalVersion.template => template,
        RetrievalVersion.remix => remix,
        RetrievalVersion.reaction =>
          _reaction.hasMatch(text) || (memeHost && moving),
      },
    );
    if (supports) return 34;
    if (versions.length == 1 &&
        versions.contains(RetrievalVersion.scene) &&
        (remix || template)) {
      return -36;
    }
    return 0;
  }
}
