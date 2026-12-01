import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../platform/windows_google_page.dart';
import 'collector_trace.dart';
import 'models.dart';
import 'query_plan.dart';
import 'web_collectors.dart';

enum DeviceGoogleStatus { results, empty, captcha, unreadable }

class DeviceGoogleResult {
  const DeviceGoogleResult(this.status, [this.assets = const []]);
  final DeviceGoogleStatus status;
  final List<MemeAsset> assets;
}

class DeviceGoogleImagesCollector {
  const DeviceGoogleImagesCollector();
  static const _android = MethodChannel('meme_searcher/google_images');
  static Future<void> _androidTail = Future<void>.value();
  static const _failed = DeviceGoogleResult(DeviceGoogleStatus.unreadable);

  static Uri searchUrl(QueryPlan plan) {
    final filters = [
      if (plan.filter == MediaFilter.gif) 'ift:gif',
      if (plan.googleRecentDays case final days?) 'qdr:d$days',
    ];
    return Uri.https('www.google.com', '/search', {
      'udm': '2',
      'q': plan.providerQuery,
      'hl': plan.isKorean ? 'ko' : 'en',
      'gl': plan.isKorean ? 'kr' : 'us',
      if (filters.isNotEmpty) 'tbs': filters.join(','),
    });
  }

  Future<DeviceGoogleResult> call(QueryPlan plan) async {
    final url = searchUrl(plan);
    final script = await rootBundle.loadString(
      'assets/search/google_images.js',
    );
    final Object? response;
    if (Platform.isWindows) {
      response = await readWindowsGooglePage(url, script);
    } else if (Platform.isAndroid) {
      final search = _androidTail.then(
        (_) => _android.invokeMethod<Object?>('search', {
          'url': url.toString(),
          'script': script,
        }),
      );
      _androidTail = search.then<void>((_) {}, onError: (_, _) {});
      response = await search;
    } else {
      return _failed;
    }
    return decode(response, plan);
  }

  static DeviceGoogleResult decode(Object? response, QueryPlan plan) {
    try {
      final page = response is String ? jsonDecode(response) : response;
      if (page is! Map) return _failed;
      final reason = page['reason'];
      if (page['status'] == 'unreadable' &&
          reason is String &&
          RegExp(r'^[a-z-]{1,40}$').hasMatch(reason)) {
        CollectorTrace.emit(
          CollectorTraceEvent(
            engine: 'google',
            rawRank: 0,
            pass: plan.relaxedDialogue ? 2 : 1,
            outcome: 'device-$reason',
          ),
        );
      }
      switch (page['status']) {
        case 'empty':
          return const DeviceGoogleResult(DeviceGoogleStatus.empty);
        case 'captcha':
          return const DeviceGoogleResult(DeviceGoogleStatus.captcha);
        case 'results':
          final items = page['items'];
          if (items is! List || items.isEmpty) return _failed;
          final assets = SerpApiMcpCollector.parseGoogleImages(items, plan);
          // A parser failure must not masquerade as Google's explicit zero.
          if (assets.isEmpty) return _failed;
          return DeviceGoogleResult(DeviceGoogleStatus.results, assets);
        default:
          return _failed;
      }
    } on FormatException {
      return _failed;
    }
  }
}
