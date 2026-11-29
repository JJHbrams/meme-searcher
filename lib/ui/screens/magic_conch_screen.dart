import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

const _conchViewType = 'dev.memesearcher.meme_searcher/magic_conch';
const _mediaActionsChannel = MethodChannel(
  'dev.memesearcher.meme_searcher/media_actions',
);

bool _windowsConchAudioForeground(Map? state) =>
    state?['foreground'] == true &&
    state?['visible'] == true &&
    state?['minimized'] != true;

class MagicConchScreen extends StatefulWidget {
  const MagicConchScreen({super.key});

  @override
  State<MagicConchScreen> createState() => _MagicConchScreenState();
}

class _MagicConchScreenState extends State<MagicConchScreen> {
  final _windowsController = Platform.isAndroid ? null : WebviewController();
  MethodChannel? _androidChannel;
  StreamSubscription<LoadingState>? _loading;
  Timer? _windowsFocusTimer;
  bool _windowsFocusInFlight = false;
  bool _windowsFocusForcePending = false;
  bool? _lastWindowsForeground;
  Timer? _diagnosticTimer;
  int _diagnosticSamples = 0;
  bool _diagnosticPollInFlight = false;
  late final String? _diagnosticsPath = _audioDiagnosticsPath();
  late final AppLifecycleListener _lifecycle;
  late final _ready = _openWindows();

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (_) => unawaited(_syncAudioFocus()),
    );
    if (Platform.isWindows) {
      _windowsFocusTimer = Timer.periodic(
        const Duration(milliseconds: 200),
        (_) => unawaited(_syncAudioFocus()),
      );
      unawaited(_syncAudioFocus());
    }
    if (_diagnosticsPath != null) {
      unawaited(_writeAudioDiagnostics());
      _diagnosticTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_writeAudioDiagnostics()),
      );
    }
  }

  static String? _audioDiagnosticsPath() {
    if (!Platform.isWindows) return null;
    final value = Platform.environment['MEME_CONCH_AUDIO_DIAGNOSTICS']?.trim();
    return value != null && value.isNotEmpty && p.isAbsolute(value)
        ? value
        : null;
  }

  Future<void> _writeAudioDiagnostics() async {
    final path = _diagnosticsPath;
    final controller = _windowsController;
    if (!mounted ||
        path == null ||
        controller == null ||
        _diagnosticPollInFlight) {
      return;
    }
    if (_diagnosticSamples >= 600) {
      _diagnosticTimer?.cancel();
      return;
    }
    _diagnosticSamples += 1;
    _diagnosticPollInFlight = true;
    try {
      final native = await _mediaActionsChannel
          .invokeMapMethod<String, dynamic>('getConchAudioHostState');
      Object? rawJavaScript;
      if (controller.value.isInitialized) {
        rawJavaScript = await controller.executeScript('''(() => {
            const willow = window.__memeConchWillow;
            const state = willow?.debugState?.();
            return {
              ui: document.querySelector('.app')?.dataset.scene ?? null,
              hidden: document.hidden,
              canPlay: state?.canPlay ?? null,
              pending: state?.pending ?? null,
              playerState: state?.playerState ?? null,
              currentTime: state?.currentTime ?? null,
              isMuted: state?.isMuted ?? null,
              volume: state?.volume ?? null,
              status: state?.status ?? null,
              source: state?.source ?? null,
              ready: state?.ready ?? null,
              playLatencyMs: state?.playLatencyMs ?? null,
            };
          })()''');
      }
      final record = <String, Object?>{
        'at': DateTime.now().toUtc().toIso8601String(),
        'lifecycle': WidgetsBinding.instance.lifecycleState?.name,
        'foreground': native?['foreground'] == true,
        'visible': native?['visible'] == true,
        'minimized': native?['minimized'] == true,
        'js': _safeJavaScriptAudioState(rawJavaScript),
      };
      await File(path).writeAsString(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
        flush: true,
      );
    } on FileSystemException {
      // Diagnostics are strictly opt-in and must never affect the Conch view.
    } on MissingPluginException {
      // The Windows host can disappear while the route is being removed.
    } on PlatformException {
      // The page may be navigating while the optional probe is in flight.
    } on FormatException {
      // A malformed optional script result must not surface from diagnostics.
    } finally {
      _diagnosticPollInFlight = false;
    }
  }

  static Map<String, Object?> _safeJavaScriptAudioState(Object? value) {
    final state = value is Map ? value : const <Object?, Object?>{};
    Object? select(String key) =>
        state[key] is bool || state[key] is num || state[key] is String
        ? state[key]
        : null;
    return <String, Object?>{
      'ui': select('ui'),
      'hidden': select('hidden'),
      'canPlay': select('canPlay'),
      'pending': select('pending'),
      'playerState': select('playerState'),
      'currentTime': select('currentTime'),
      'isMuted': select('isMuted'),
      'volume': select('volume'),
      'status': select('status'),
      'source': select('source'),
      'ready': select('ready'),
      'playLatencyMs': select('playLatencyMs'),
    };
  }

  void _onAndroidViewCreated(int id) {
    _androidChannel = MethodChannel('$_conchViewType/$id');
    unawaited(_syncAudioFocus());
  }

  Future<void> _syncAudioFocus({bool force = false}) async {
    if (!mounted) return;
    final android = _androidChannel;
    if (android != null) {
      final foreground =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      try {
        await android.invokeMethod<void>('setForeground', foreground);
      } on MissingPluginException {
        // The platform view may have been removed during a lifecycle transition.
      } on PlatformException {
        // A navigation can replace the document while the script is in flight.
      }
      return;
    }
    if (!Platform.isWindows) return;
    if (_windowsFocusInFlight) {
      _windowsFocusForcePending |= force;
      return;
    }
    _windowsFocusInFlight = true;
    try {
      final state = await _mediaActionsChannel.invokeMapMethod<String, dynamic>(
        'getConchAudioHostState',
      );
      final foreground = _windowsConchAudioForeground(state);
      await _deliverWindowsAudioFocus(foreground, force: force);
    } on MissingPluginException {
      await _deliverWindowsAudioFocus(false, force: force);
    } on PlatformException {
      await _deliverWindowsAudioFocus(false, force: force);
    } finally {
      _windowsFocusInFlight = false;
      if (_windowsFocusForcePending && mounted) {
        _windowsFocusForcePending = false;
        unawaited(_syncAudioFocus(force: true));
      }
    }
  }

  Future<void> _deliverWindowsAudioFocus(
    bool foreground, {
    bool force = false,
  }) async {
    final windows = _windowsController;
    if (!mounted || windows == null || !windows.value.isInitialized) return;
    if (!force && _lastWindowsForeground == foreground) return;
    try {
      final delivered = await windows.executeScript(
        'Boolean(window.__memeConchAudio && '
        '(window.__memeConchAudio.setForeground($foreground), true))',
      );
      if (mounted && delivered == true) _lastWindowsForeground = foreground;
    } on MissingPluginException {
      // The controller can be disposed while a native focus read is in flight.
    } on PlatformException {
      // A reload can replace the document before its focus state is delivered.
    }
  }

  Future<bool> _openWindows() async {
    final controller = _windowsController!;
    if (await WebviewController.getWebViewVersion() == null) return false;
    if (!mounted) return false;
    final directory = p.join(
      p.dirname(Platform.resolvedExecutable),
      'data',
      'flutter_assets',
      'assets',
      'magical_conch',
    );
    if (!await File(p.join(directory, 'index.html')).exists()) {
      throw StateError('Missing bundled Magical Conch app');
    }
    if (!mounted) return false;
    await WebviewController.initializeEnvironment(
      additionalArguments: '--autoplay-policy=no-user-gesture-required',
    );
    if (!mounted) return false;
    await controller.initialize();
    if (!mounted) return false;
    _loading = controller.loadingState.listen((state) {
      if (state == LoadingState.navigationCompleted) {
        unawaited(_syncAudioFocus(force: true));
      }
    });
    await controller.addVirtualHostNameMapping(
      'conch.example',
      directory,
      WebviewHostResourceAccessKind.deny,
    );
    if (!mounted) return false;
    await controller.loadUrl('https://conch.example/index.html');
    return true;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _windowsFocusTimer?.cancel();
    _windowsFocusForcePending = false;
    _diagnosticTimer?.cancel();
    unawaited(_loading?.cancel());
    unawaited(_deliverWindowsAudioFocus(false, force: true));
    unawaited(_windowsController?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Platform.isAndroid
      ? AndroidView(
          viewType: _conchViewType,
          onPlatformViewCreated: _onAndroidViewCreated,
        )
      : _buildWindowsWebView();

  Widget _buildWindowsWebView() => FutureBuilder<bool>(
    future: _ready,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(
          child: CircularProgressIndicator(semanticsLabel: '소라고동 여는 중'),
        );
      }
      if (snapshot.data == true) {
        return Webview(
          _windowsController!,
          permissionRequested: (_, _, _) => WebviewPermissionDecision.deny,
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                snapshot.hasError
                    ? '소라고동을 열지 못했어요. 배포 ZIP 전체를 풀었는지 확인한 뒤 다시 열어 주세요.'
                    : '소라고동을 열려면 Microsoft Edge WebView2 런타임이 필요해요.',
                textAlign: TextAlign.center,
              ),
              if (!snapshot.hasError)
                TextButton(
                  onPressed: () async {
                    final url = Uri.https(
                      'developer.microsoft.com',
                      '/microsoft-edge/webview2/',
                    );
                    await launchUrl(url, mode: LaunchMode.externalApplication);
                  },
                  child: const Text('WebView2 다운로드'),
                ),
            ],
          ),
        ),
      );
    },
  );
}
