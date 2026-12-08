import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'collector_trace.dart';
import 'meme_source_policy.dart';
import 'models.dart';
import 'query_plan.dart';

const _mcpProtocolVersion = '2025-06-18';
const _maxProviderResults = 32;

class SerpApiSearchQuotaException extends StateError {
  SerpApiSearchQuotaException() : super('SerpApi search limit reached');
}

/// Collects Google Images through SerpApi's stateful, official MCP endpoint.
class SerpApiMcpCollector {
  SerpApiMcpCollector({http.Client? client})
    : _client = client ?? http.Client();

  final http.Client _client;
  static final Uri endpoint = Uri.parse('https://mcp.serpapi.com/mcp');

  Future<List<MemeAsset>> call(QueryPlan plan, String apiKey) async {
    final baseHeaders = <String, String>{
      'content-type': 'application/json',
      'accept': 'application/json, text/event-stream',
      'MCP-Protocol-Version': _mcpProtocolVersion,
    };
    final initialize = await _rpc(
      baseHeaders,
      1,
      'initialize',
      <String, dynamic>{
        'protocolVersion': _mcpProtocolVersion,
        'capabilities': <String, dynamic>{},
        'clientInfo': <String, dynamic>{
          'name': 'meme-drawer',
          'version': '1.0',
        },
      },
    );
    final protocol = initialize['protocolVersion'] is String
        ? initialize['protocolVersion'] as String
        : _mcpProtocolVersion;
    baseHeaders['MCP-Protocol-Version'] = protocol;

    // Initialization notifications must remain unauthenticated.
    await _post(baseHeaders, <String, dynamic>{
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
      'params': <String, dynamic>{},
    });

    final authHeaders = Map<String, String>.from(baseHeaders)
      ..['authorization'] = 'Bearer $apiKey';
    final params = <String, dynamic>{
      'engine': 'google_images',
      'q': plan.providerQuery,
      'gl': _countryFor(plan),
      'hl': _languageFor(plan),
      if (plan.googleRecentDays case final days?) ...{
        'period_unit': 'd',
        'period_value': days,
      },
      if (plan.filter == MediaFilter.gif) 'tbs': 'ift:gif',
    };
    final result = await _rpc(authHeaders, 2, 'tools/call', <String, dynamic>{
      'name': 'search',
      'arguments': <String, dynamic>{'params': params, 'mode': 'complete'},
      '_meta': <String, dynamic>{'protocolVersion': protocol},
    });
    return _assetsFromMcp(result, plan);
  }

  Future<Map<String, dynamic>> _rpc(
    Map<String, String> headers,
    int id,
    String method,
    Map<String, dynamic> params,
  ) async {
    final response = await _post(headers, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    final decoded = _decodeRpc(response.body);
    if (decoded['error'] != null) {
      _throwSearchError(decoded['error']);
    }
    final result = decoded['result'];
    if (result is! Map) {
      throw const FormatException('Invalid SerpApi MCP response');
    }
    return Map<String, dynamic>.from(result);
  }

  Future<http.Response> _post(
    Map<String, String> headers,
    Map<String, dynamic> request,
  ) async {
    late http.Response response;
    try {
      response = await _client
          .post(endpoint, headers: headers, body: jsonEncode(request))
          .timeout(const Duration(seconds: 20));
    } on SocketException {
      throw StateError('SerpApi MCP connection failed');
    } on HttpException {
      throw StateError('SerpApi MCP connection failed');
    }
    if (response.statusCode == HttpStatus.tooManyRequests) {
      throw SerpApiSearchQuotaException();
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _throwSearchError(response.body);
    }
    final nextSession = response.headers['mcp-session-id'];
    if (nextSession != null && nextSession.isNotEmpty) {
      headers['Mcp-Session-Id'] = nextSession;
    }
    return response;
  }

  Map<String, dynamic> _decodeRpc(String body) {
    final clean = body.trim();
    if (clean.isEmpty) throw const FormatException('Invalid MCP response');
    if (clean.startsWith('{')) return _jsonMap(clean);
    Map<String, dynamic>? last;
    for (final rawLine in clean.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trimLeft();
      if (!line.startsWith('data:')) continue;
      try {
        last = _jsonMap(line.substring(5).trim());
      } on FormatException {
        // Ignore malformed intermediate SSE events; retain the last valid event.
      }
    }
    if (last == null) throw const FormatException('Invalid MCP response');
    return last;
  }

  Map<String, dynamic> _jsonMap(String value) {
    final decoded = jsonDecode(value);
    if (decoded is! Map) throw const FormatException('Invalid MCP response');
    return Map<String, dynamic>.from(decoded);
  }

  List<MemeAsset> _assetsFromMcp(Map<String, dynamic> result, QueryPlan plan) {
    if (result['isError'] == true) _throwSearchError(result['content']);
    dynamic payload = _structuredPayload(result['structuredContent']);
    payload ??= _contentPayload(result['content']);
    if (payload is Map && payload['error'] != null) {
      _throwSearchError(payload['error']);
    }
    if (payload is! Map) return const [];
    final images = payload['images_results'] ?? payload['imagesResults'];
    if (images is! List) return const [];
    return parseGoogleImages(images, plan);
  }

  /// Both Google transports use the same identity, ranks and source policy.
  static List<MemeAsset> parseGoogleImages(List images, QueryPlan plan) {
    final seen = <String>{};
    final hiddenOriginals = <String>{};
    final assets = <MemeAsset>[];
    var providerRank = 0;
    final pass = plan.relaxedDialogue ? 2 : 1;
    for (var index = 0; index < images.length; index++) {
      final item = images[index];
      final rawRank = index + 1;
      if (item is! Map) {
        _trace('invalid-row', rawRank, pass);
        continue;
      }
      final asset = _fromGoogle(
        Map<String, dynamic>.from(item),
        providerRank + 1,
      );
      if (asset == null) {
        _trace(
          'invalid-url',
          rawRank,
          pass,
          title: cleanText(_string(item['title'])),
          sourceUrl: _string(item['link']),
        );
        continue;
      }
      if (hasHiddenMemeSource(asset)) {
        // Preserve a hidden duplicate even if it arrives after its public
        // twin: ranking needs its evidence to veto the canonical URL.
        final firstCanonical = seen.add(asset.originalUrl!);
        if (hiddenOriginals.add(asset.originalUrl!)) assets.add(asset);
        if (firstCanonical) providerRank++;
        _traceAsset(asset, rawRank, pass, 'hidden-source');
        continue;
      }
      if (!seen.add(asset.originalUrl!)) {
        traceCollectedCandidate(
          asset,
          engine: 'google',
          rawRank: rawRank,
          pass: pass,
          outcome: 'duplicate',
        );
        continue;
      }
      if (assets.length >= _maxProviderResults) {
        traceCollectedCandidate(
          asset,
          engine: 'google',
          rawRank: rawRank,
          pass: pass,
          outcome: 'cap',
        );
        continue;
      }
      assets.add(asset);
      providerRank++;
      traceCollectedCandidate(
        asset,
        engine: 'google',
        rawRank: rawRank,
        pass: pass,
        outcome: 'returned',
      );
    }
    return assets;
  }

  static final _quotaMessage = RegExp(
    r'quota|rate[\s-]+limit|out of searches|no searches left|(?:search(?:es)?|monthly|hourly|account|plan)[\s_-]+(?:quota|limits?)|(?:exceeded|exhausted).{0,35}(?:quota|search(?:es)?|limit)',
    caseSensitive: false,
  );

  Never _throwSearchError(Object? error) {
    if (_quotaMessage.hasMatch(error.toString())) {
      throw SerpApiSearchQuotaException();
    }
    throw StateError('SerpApi MCP request failed');
  }

  dynamic _structuredPayload(dynamic structured) {
    dynamic value;
    if (structured is Map) {
      value = structured['result'] ?? structured;
    } else if (structured is String) {
      value = structured;
    }
    if (value is String) {
      try {
        return jsonDecode(value);
      } on FormatException {
        return null;
      }
    }
    return value;
  }

  dynamic _contentPayload(dynamic content) {
    if (content is! List) return null;
    for (final item in content) {
      if (item is! Map || item['text'] is! String) continue;
      try {
        return jsonDecode(item['text'] as String);
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  static MemeAsset? _fromGoogle(Map<String, dynamic> item, int rank) {
    final original = safePublicUrl(
      _string(item['original']) ?? _string(item['original_image']),
    );
    if (original == null) return null;
    final preview = safePublicUrl(_string(item['thumbnail']));
    final source = safePublicUrl(_string(item['link']));
    final title = cleanText(_string(item['title'])) ?? 'Google 이미지';
    final format =
        knownImageFormat(_string(item['format'])) ??
        imageFormatFromUrl(original);
    return MemeAsset(
      id: 'web-google-${original.hashCode}',
      title: title,
      origin: 'web',
      originalUrl: original,
      previewUrl: preview,
      sourceUrl: source,
      formatHint: format,
      engines: const ['google'],
      providerRanks: {'google': rank},
      originalProviderRank: rank,
      animated: format == 'GIF',
    );
  }

  static void _trace(
    String outcome,
    int rawRank,
    int pass, {
    String? title,
    String? sourceUrl,
  }) => CollectorTrace.emit(
    CollectorTraceEvent(
      engine: 'google',
      rawRank: rawRank,
      pass: pass,
      outcome: outcome,
      title: collectorTraceText(title),
      sourceHost: collectorTraceSourceHost(sourceUrl),
    ),
  );

  static void _traceAsset(
    MemeAsset asset,
    int rawRank,
    int pass,
    String outcome,
  ) => traceCollectedCandidate(
    asset,
    engine: 'google',
    rawRank: rawRank,
    pass: pass,
    outcome: outcome,
  );
}

/// Collects image metadata embedded in Naver image search documents.
class NaverImageCollector {
  NaverImageCollector({http.Client? client})
    : _client = client ?? http.Client();
  final http.Client _client;

  Future<List<MemeAsset>> call(QueryPlan plan) async {
    final uri = Uri.https('search.naver.com', '/search.naver', <String, String>{
      'where': 'image',
      'query': plan.naverQuery,
    });
    final response = await _client
        .get(uri, headers: const {'user-agent': 'Mozilla/5.0'})
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw StateError('Naver image search failed');
    }
    if (_isRestrictedDocument(response.body)) {
      // An HTTP 200 challenge is not a valid zero-result response. Do not
      // retry it here: doing so would amplify a provider-side restriction.
      CollectorTrace.emit(
        CollectorTraceEvent(
          engine: 'naver',
          rawRank: 0,
          pass: plan.relaxedDialogue ? 2 : 1,
          outcome: 'challenge',
        ),
      );
      throw StateError('Naver image search failed');
    }
    return _assetsFromHtml(response.body, plan);
  }

  List<MemeAsset> _assetsFromHtml(String html, QueryPlan plan) {
    final seen = <String>{};
    final hiddenOriginals = <String>{};
    final assets = <MemeAsset>[];
    final hiddenEvidence = <MemeAsset>[];
    final dialogueFallback = <MemeAsset>[];
    final originalScenes = <MemeAsset>[];
    final rawRanks = <MemeAsset, int>{};
    var rawRank = 0;
    var providerRank = 0;
    final pass = plan.relaxedDialogue ? 2 : 1;
    for (final item in _objectsWithOriginalUrl(html)) {
      rawRank++;
      final original = safePublicUrl(_string(item['originalUrl']));
      if (original == null) {
        _trace(
          'invalid-url',
          rawRank,
          pass,
          title: cleanText(_string(item['title'])),
          sourceUrl: _string(item['link']),
        );
        continue;
      }
      final source = safePublicUrl(_string(item['link']));
      final preview =
          safePublicUrl(_string(item['viewerThumb'])) ??
          safePublicUrl(_string(item['thumb332'])) ??
          safePublicUrl(_string(item['thumb280']));
      final title =
          cleanText(_string(item['title'])) ??
          cleanText(_string(item['writerTitle'])) ??
          '웹 이미지';
      final hint =
          knownImageFormat(_string(item['iconInfo'])) ??
          imageFormatFromUrl(original);
      final asset = MemeAsset(
        id: 'web-naver-${original.hashCode}',
        title: title,
        origin: 'web',
        originalUrl: original,
        previewUrl: preview,
        sourceUrl: source,
        formatHint: hint,
        engines: const ['naver'],
        providerRanks: {'naver': providerRank + 1},
        originalProviderRank: providerRank + 1,
        animated: hint == 'GIF',
      );
      if (hasHiddenMemeSource(asset)) {
        // It must reach ranking even when it does not match the requested
        // concept or arrives after the public version of its original URL.
        final firstCanonical = seen.add(original);
        if (hiddenOriginals.add(original)) {
          hiddenEvidence.add(asset);
          rawRanks[asset] = rawRank;
        }
        if (firstCanonical) providerRank++;
        _traceAsset(asset, rawRank, pass, 'hidden-source');
        continue;
      }
      if (!seen.add(original)) {
        _traceAsset(asset, rawRank, pass, 'duplicate');
        continue;
      }
      providerRank++;
      rawRanks[asset] = rawRank;
      if (assets.length >= _maxProviderResults &&
          plan.memeIntent?.prefersOriginalScenes != true) {
        _traceAsset(asset, rawRank, pass, 'cap');
        continue;
      }
      final decision = _matchConcept(asset, plan);
      switch (decision.match) {
        case _ConceptMatch.exact:
          if (assets.length < _maxProviderResults) {
            assets.add(asset);
          } else {
            final hasOriginalEvidence =
                plan.memeIntent?.hasOriginalSceneEvidence(asset) == true;
            if (hasOriginalEvidence && originalScenes.length < 8) {
              originalScenes.add(asset);
            } else {
              _traceAsset(
                asset,
                rawRank,
                pass,
                hasOriginalEvidence ? 'fallback-cap' : 'cap',
              );
            }
          }
        case _ConceptMatch.dialogue:
          final hasFallbackSlot = dialogueFallback.length < 8;
          final hasOriginalEvidence =
              plan.memeIntent?.hasOriginalSceneEvidence(asset) == true;
          final hasOriginalSlot =
              hasOriginalEvidence && originalScenes.length < 8;
          if (hasFallbackSlot) dialogueFallback.add(asset);
          if (hasOriginalSlot) originalScenes.add(asset);
          if (!hasFallbackSlot && !hasOriginalSlot) {
            _traceAsset(asset, rawRank, pass, 'fallback-cap');
          }
        case _ConceptMatch.none:
          _traceAsset(asset, rawRank, pass, decision.reason);
          break;
      }
    }
    final visible = assets.isEmpty
        ? () {
            final selected = originalScenes.map((scene) => scene.id).toSet();
            return [
              ...originalScenes,
              ...dialogueFallback.where(
                (asset) => !selected.contains(asset.id),
              ),
            ].take(8).toList();
          }()
        : [
            ...assets.take(_maxProviderResults - originalScenes.length),
            ...originalScenes,
          ];
    final visibleIds = visible.map((asset) => asset.id).toSet();
    for (final asset in assets.where(
      (asset) => !visibleIds.contains(asset.id),
    )) {
      _traceAsset(asset, rawRanks[asset] ?? 0, pass, 'cap');
    }
    for (final asset in [
      ...dialogueFallback,
      ...originalScenes,
    ].where((asset) => !visibleIds.contains(asset.id))) {
      _traceAsset(asset, rawRanks[asset] ?? 0, pass, 'fallback-cap');
    }
    final returned = [...visible, ...hiddenEvidence];
    for (final asset in returned) {
      _traceAsset(asset, rawRanks[asset] ?? 0, pass, 'returned');
    }
    return returned;
  }

  void _trace(
    String outcome,
    int rawRank,
    int pass, {
    String? title,
    String? sourceUrl,
  }) => CollectorTrace.emit(
    CollectorTraceEvent(
      engine: 'naver',
      rawRank: rawRank,
      pass: pass,
      outcome: outcome,
      title: collectorTraceText(title),
      sourceHost: collectorTraceSourceHost(sourceUrl),
    ),
  );

  void _traceAsset(MemeAsset asset, int rawRank, int pass, String outcome) =>
      traceCollectedCandidate(
        asset,
        engine: 'naver',
        rawRank: rawRank,
        pass: pass,
        outcome: outcome,
      );

  Iterable<Map<String, dynamic>> _objectsWithOriginalUrl(String value) sync* {
    final key = RegExp(r'"originalUrl"\s*:');
    for (final match in key.allMatches(value)) {
      final object = _objectAt(value, match.start);
      if (object == null) continue;
      try {
        final decoded = jsonDecode(object);
        if (decoded is Map) yield Map<String, dynamic>.from(decoded);
      } on FormatException {
        continue;
      }
    }
  }

  String? _objectAt(String value, int keyOffset) {
    final start = value.lastIndexOf('{', keyOffset);
    if (start < 0) return null;
    var depth = 0;
    var quoted = false;
    var escaped = false;
    for (var index = start; index < value.length; index++) {
      final char = value[index];
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (char == r'\') {
          escaped = true;
        } else if (char == '"') {
          quoted = false;
        }
        continue;
      }
      if (char == '"') {
        quoted = true;
      } else if (char == '{') {
        depth++;
      } else if (char == '}' && --depth == 0) {
        return value.substring(start, index + 1);
      }
    }
    return null;
  }
}

enum _ConceptMatch { exact, dialogue, none }

class _ConceptDecision {
  const _ConceptDecision(this.match, this.reason);
  final _ConceptMatch match;
  final String reason;
}

_ConceptDecision _matchConcept(MemeAsset asset, QueryPlan plan) {
  final intent = plan.memeIntent;
  if (plan.relaxedDialogue) {
    if (plan.literalNaverRetry &&
        intent?.matchesExactDialogue(asset) != true &&
        intent?.acceptsDialogueFallback(asset) != true) {
      return const _ConceptDecision(_ConceptMatch.none, 'concept-miss');
    }
    return plan.matchesRelaxedWebResult(asset)
        ? const _ConceptDecision(_ConceptMatch.exact, 'exact')
        : const _ConceptDecision(_ConceptMatch.none, 'concept-miss');
  }
  final text = compactMemeText(
    '${asset.title} ${asset.sourceUrl ?? ''} ${asset.originalUrl ?? ''}',
  );
  final core = plan.coreTerms
      .map(compactMemeText)
      .where((term) => term.isNotEmpty);
  final context = plan.contextTerms
      .map(compactMemeText)
      .where((term) => term.isNotEmpty);
  final required = plan.requiredContext
      .map(compactMemeText)
      .where((term) => term.isNotEmpty);
  final tags = plan.tagTerms
      .map(compactMemeText)
      .where((term) => term.isNotEmpty);
  if (tags.isNotEmpty &&
      !tags.every((term) => plan.matchesRequiredTerm(text, term))) {
    return const _ConceptDecision(_ConceptMatch.none, 'tag-miss');
  }
  if (required.isNotEmpty &&
      !required.every((term) => plan.matchesRequiredTerm(text, term))) {
    return const _ConceptDecision(_ConceptMatch.none, 'required-context-miss');
  }
  if (plan.learnedSceneTerms.isNotEmpty) {
    return plan.matchesLearnedScene(text)
        ? const _ConceptDecision(_ConceptMatch.exact, 'exact')
        : const _ConceptDecision(_ConceptMatch.none, 'concept-miss');
  }
  if (intent?.acceptsNaver(asset) == true ||
      intent?.matchesExactDialogue(asset) == true) {
    return const _ConceptDecision(_ConceptMatch.exact, 'exact');
  }
  if (core.isEmpty) {
    return context.isEmpty || context.any(text.contains)
        ? const _ConceptDecision(_ConceptMatch.exact, 'exact')
        : const _ConceptDecision(_ConceptMatch.none, 'required-context-miss');
  }
  if (core.any(text.contains)) {
    return const _ConceptDecision(_ConceptMatch.exact, 'exact');
  }
  return intent?.acceptsDialogueFallback(asset) == true
      ? const _ConceptDecision(_ConceptMatch.dialogue, 'dialogue-fallback')
      : const _ConceptDecision(_ConceptMatch.none, 'concept-miss');
}

bool _isRestrictedDocument(String html) {
  final text = html.toLowerCase();
  // Naver's restricted page has a user-facing Korean block message. Do not
  // treat a generic `captcha` string as a challenge: healthy result documents
  // can legitimately contain third-party scripts mentioning one.
  if (const ['보안문자', '비정상적인 접근', '자동화된 접근'].any(text.contains)) {
    return true;
  }
  return text.contains('search.naver.com') &&
      text.contains('captcha') &&
      (text.contains('차단') || text.contains('제한'));
}

String? safePublicUrl(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  final address = InternetAddress.tryParse(uri.host);
  if (address != null && !_isPublicAddress(address)) return null;
  return uri.toString();
}

bool _isPublicAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return false;
  }
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    final first = bytes[0];
    final second = bytes[1];
    if (first == 0 || first == 10 || first == 127 || first >= 224) return false;
    if (first == 169 && second == 254) return false;
    if (first == 172 && second >= 16 && second <= 31) return false;
    if (first == 192 && second == 168) return false;
    if (first == 100 && second >= 64 && second <= 127) return false;
  } else if (bytes.isNotEmpty && (bytes[0] & 0xfe) == 0xfc) {
    return false;
  }
  return true;
}

String? cleanText(String? value) {
  if (value == null) return null;
  final text = value
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return text.isEmpty ? null : text;
}

String? _string(dynamic value) => value is String ? value : null;

String _countryFor(QueryPlan plan) => plan.isKorean ? 'kr' : 'us';
String _languageFor(QueryPlan plan) => plan.isKorean ? 'ko' : 'en';
