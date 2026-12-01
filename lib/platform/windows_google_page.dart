import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import 'windows_webview_environment.dart';

const _terminalStatuses = <String>{'results', 'empty', 'captcha', 'unreadable'};

/// Reads one already-rendered Google search document through the normal
/// WebView2 runtime. The caller supplies only a synchronous page-reading
/// script; the adapter never clicks, reloads, changes the browser profile, or
/// changes the WebView environment used by Magical Conch.
Future<void> _googlePageTail = Future<void>.value();

Future<Map<String, dynamic>> readWindowsGooglePage(Uri url, String script) {
  final previous = _googlePageTail;
  final result = previous
      .catchError((_) {})
      .then<Map<String, dynamic>>((_) => _readWindowsGooglePage(url, script));
  _googlePageTail = result.then<void>((_) {}, onError: (_, _) {});
  return result;
}

Future<Map<String, dynamic>> _readWindowsGooglePage(
  Uri url,
  String script,
) async {
  if (!Platform.isWindows ||
      !_isAllowedGoogleSearch(url) ||
      script.trim().isEmpty) {
    return const {'status': 'unreadable', 'reason': 'preflight'};
  }

  final controller = WebviewController();
  StreamSubscription<String>? urlSubscription;
  StreamSubscription<WebErrorStatus>? errorSubscription;
  StreamSubscription<WebviewDownloadEvent>? downloadSubscription;
  StreamSubscription<LoadingState>? loadingSubscription;
  var navigationCompleted = false;
  var unsafeTopLevelUrl = false;
  var navigationFailed = false;
  var downloadStarted = false;
  try {
    if (await WebviewController.getWebViewVersion() == null) {
      return const {'status': 'unreadable', 'reason': 'runtime-missing'};
    }
    await initializeWindowsWebViewEnvironment();
    await controller.initialize();
    await controller.setSize(const Size(1280, 800));
    await controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
    await controller.setDevToolsEnabled(false);
    await controller.setZoomControlEnabled(false);

    urlSubscription = controller.url.listen((value) {
      final current = Uri.tryParse(value);
      if (current?.scheme == 'about' && current?.path == 'blank') return;
      if (current == null || !_isAllowedGoogleSearch(current)) {
        unsafeTopLevelUrl = true;
      }
    });
    errorSubscription = controller.onLoadError.listen((_) {
      navigationFailed = true;
    });
    downloadSubscription = controller.onDownloadEvent.listen((_) {
      downloadStarted = true;
      unawaited(controller.stop());
    });
    loadingSubscription = controller.loadingState.listen((state) {
      if (state == LoadingState.navigationCompleted) navigationCompleted = true;
    });

    // Exactly one top-level navigation. The shared default environment is
    // deliberately left untouched so Conch's profile and controller survive.
    await controller.loadUrl(url.toString());
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (DateTime.now().isBefore(deadline)) {
      if (unsafeTopLevelUrl || navigationFailed || downloadStarted) {
        return {
          'status': 'unreadable',
          'reason': unsafeTopLevelUrl
              ? 'top-level-url'
              : navigationFailed
              ? 'load-error'
              : 'download',
        };
      }
      if (!navigationCompleted) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        continue;
      }

      final current = await controller.executeScript('location.href');
      final currentUrl = current is String ? Uri.tryParse(current) : null;
      if (currentUrl == null || !_isAllowedGoogleSearch(currentUrl)) {
        return const {'status': 'unreadable', 'reason': 'current-url'};
      }
      final pageResult = _asPageResult(await controller.executeScript(script));
      final status = pageResult['status'];
      if (status == 'pending') {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        continue;
      }
      if (status is String && _terminalStatuses.contains(status)) {
        return pageResult;
      }
      return const {'status': 'unreadable', 'reason': 'script-shape'};
    }
    return {
      'status': 'unreadable',
      'reason': navigationCompleted ? 'script-timeout' : 'navigation-timeout',
    };
  } on MissingPluginException {
    return const {'status': 'unreadable', 'reason': 'plugin-missing'};
  } on PlatformException {
    return const {'status': 'unreadable', 'reason': 'platform'};
  } on FormatException {
    return const {'status': 'unreadable', 'reason': 'script-format'};
  } finally {
    await loadingSubscription?.cancel();
    await downloadSubscription?.cancel();
    await errorSubscription?.cancel();
    await urlSubscription?.cancel();
    await controller.dispose();
  }
}

Map<String, dynamic> _asPageResult(Object? raw) {
  Object? decoded = raw;
  if (raw is String) {
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const {'status': 'unreadable', 'reason': 'script-json'};
    }
  }
  if (decoded is! Map) {
    return const {'status': 'unreadable', 'reason': 'script-not-map'};
  }
  final result = <String, dynamic>{
    for (final entry in decoded.entries) entry.key.toString(): entry.value,
  };
  return result['status'] is String
      ? result
      : const {'status': 'unreadable', 'reason': 'script-status'};
}

bool _isAllowedGoogleSearch(Uri url) {
  final host = url.host.toLowerCase();
  return url.scheme == 'https' &&
      (host == 'google.com' || host.endsWith('.google.com')) &&
      (url.path == '/search' || url.path == '/sorry' || url.path == '/sorry/');
}
