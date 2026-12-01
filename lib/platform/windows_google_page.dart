import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import 'windows_webview_environment.dart';

const _terminalStatuses = <String>{'results', 'empty', 'captcha', 'unreadable'};

// A controller owns a single page. Simultaneous callers share the runtime
// without having to drive the same page or its preview controls.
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
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  Future<T> bounded<T>(Future<T> operation) =>
      operation.timeout(deadline.difference(DateTime.now()));
  StreamSubscription<String>? urlSubscription;
  StreamSubscription<WebErrorStatus>? errorSubscription;
  StreamSubscription<WebviewDownloadEvent>? downloadSubscription;
  StreamSubscription<LoadingState>? loadingSubscription;
  var navigationCompleted = false;
  var unsafeTopLevelUrl = false;
  var navigationFailed = false;
  var downloadStarted = false;
  try {
    if (await bounded(WebviewController.getWebViewVersion()) == null) {
      return const {'status': 'unreadable', 'reason': 'runtime-missing'};
    }
    await bounded(initializeWindowsWebViewEnvironment());
    await bounded(controller.initialize());
    await bounded(controller.setSize(const Size(1280, 800)));
    await bounded(
      controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny),
    );
    await bounded(controller.setDevToolsEnabled(false));
    await bounded(controller.setZoomControlEnabled(false));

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
    await bounded(controller.loadUrl(url.toString()));
    final pageDeadline = DateTime.now().add(const Duration(seconds: 12));
    while (DateTime.now().isBefore(pageDeadline) &&
        DateTime.now().isBefore(deadline)) {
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

      final current = await bounded(controller.executeScript('location.href'));
      final currentUrl = current is String ? Uri.tryParse(current) : null;
      if (currentUrl == null || !_isAllowedGoogleSearch(currentUrl)) {
        return const {'status': 'unreadable', 'reason': 'current-url'};
      }
      final pageResult = _asPageResult(
        await bounded(controller.executeScript(script)),
      );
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
  } on TimeoutException {
    return const {'status': 'unreadable', 'reason': 'runtime-timeout'};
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
    // dispose() also waits for a pending native initialization. Cleanup keeps
    // running if Windows has stopped answering, without blocking the fallback.
    await controller.dispose().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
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
      (host == 'www.google.com' || host == 'google.com') &&
      url.userInfo.isEmpty &&
      url.port == 443 &&
      (url.path == '/search' || url.path == '/sorry' || url.path == '/sorry/');
}
