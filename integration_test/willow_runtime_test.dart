import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meme_searcher/ui/screens/magic_conch_screen.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final live =
      Platform.isWindows && Platform.environment['WILLOW_LIVE_TEST'] == '1';
  testWidgets(
    'Willow entry plays the configured jingle without spending a wish',
    (tester) async {
      expect(
        Platform.environment['WEBVIEW2_USER_DATA_FOLDER'],
        isNotEmpty,
        reason: 'A separate test WebView profile is required to preserve real daily state.',
      );
      // Controlled native-host regression. Reproduce WebView focus with Flutter
      // inactive; actual normal EXE foreground/output is verified separately.
      var hostForeground = true;
      var hostVisible = true;
      var hostMinimized = false;
      Completer<void>? nextHostReadGate;
      Completer<void>? nextHostReadStarted;
      const hostChannel = MethodChannel(
        'dev.memesearcher.meme_searcher/media_actions',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(hostChannel, (call) async {
            if (call.method == 'getConchAudioHostState') {
              final gate = nextHostReadGate;
              if (gate != null) {
                nextHostReadGate = null;
                nextHostReadStarted?.complete();
                await gate.future;
              }
              return {
                'foreground': hostForeground,
                'visible': hostVisible,
                'minimized': hostMinimized,
              };
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(hostChannel, null);
      });
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: MagicConchScreen())),
      );
      final until = DateTime.now().add(const Duration(seconds: 35));
      while (find.byType(Webview).evaluate().isEmpty &&
          DateTime.now().isBefore(until)) {
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(find.byType(Webview), findsOneWidget);
      var controller = tester.widget<Webview>(find.byType(Webview)).controller;
      Future<dynamic> js(String script) =>
          tester.runAsync(() => controller.executeScript(script));
      final report = <String, dynamic>{};
      Future<void> waitJs(String script, {int seconds = 40}) async {
        final end = DateTime.now().add(Duration(seconds: seconds));
        while (DateTime.now().isBefore(end)) {
          try {
            if (await js(script) == true) return;
          } catch (_) {
            /* A reload can replace the JS context. */
          }
          await tester.pump(const Duration(milliseconds: 150));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
          );
        }
        final diagnostic = await js(
          r'''({ui:window.__conch?.ui,hidden:document.hidden,
        canPlay:window.__memeConchAudio?.canPlay,pending:window.__memeConchWillow?.pending,
        status:window.__memeConchWillow?.debugState?.(),
        audioSrc:window.__memeConchWillow?.element?.currentSrc,
        daily:localStorage.getItem('willow:daily'),diagnostics:window.__memeConchWillow?.diagnostics})''',
        );
        report['timeout'] = diagnostic;
        report['status'] = 'failed';
        final out = Platform.environment['WILLOW_RUNTIME_REPORT'];
        if (out != null) {
          await File(
            out,
          ).writeAsString(const JsonEncoder.withIndent('  ').convert(report));
        }
        // ignore: avoid_print
        print('WILLOW_TIMEOUT ${jsonEncode(diagnostic)}');
        fail('Timed out waiting for native WebView condition: $script');
      }

      await waitJs(
        'Boolean(window.__conch && window.__memeConchAudio && window.__memeConchWillow)',
      );
      const snapshot = r'''(() => {
      const w = window.__memeConchWillow;
      const d=w?.debugState?.() ?? {};
      let state=({playing:1,paused:2,ended:0,buffering:3,cued:5})[d.playerState] ?? null;
      let time=d.currentTime ?? null, muted=d.isMuted ?? d.muted ?? null, volume=d.volume ?? null;
      return {ui:window.__conch?.ui, hidden:document.hidden, visibility:document.visibilityState,
        canPlay:window.__memeConchAudio?.canPlay,pending:w?.pending,
        status:w?.status,playerState:state,currentTime:time,muted,volume,
        source:d.source, ready:d.ready, playLatencyMs:d.playLatencyMs,
        audioSrc:w?.element?.currentSrc,daily:localStorage.getItem('willow:daily'),
        requests:window.__conch?.requests?.length,diagnostics:d};
    })()''';
      report['loaded'] = await js(snapshot);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 250));
      await js(
        "window.__conch.switchTo('conch');localStorage.removeItem('willow:daily');if(document.querySelector('.mute-toggle').getAttribute('aria-pressed')==='true')document.querySelector('.mute-toggle').click();true",
      );
      await js("window.__conch.switchTo('willow');true");
      const playing =
          'Boolean(window.__memeConchWillow?.debugState?.()?.playerState === "playing" && typeof window.__memeConchWillow.debugState().isMuted === "boolean" && typeof window.__memeConchWillow.debugState().volume === "number")';
      await waitJs(playing, seconds: 10);
      final initial = await js(snapshot) as Map;
      report['firstEntry'] = initial;
      report['hostStateControlled'] = true;
      report['flutterLifecycleAtEntry'] = binding.lifecycleState?.name;
      expect(binding.lifecycleState, AppLifecycleState.inactive);
      expect(initial['daily'], isNull);
      expect(initial['requests'], 0);
      expect(initial['playerState'], 1);
      expect(initial['source'], 'local');
      expect(initial['ready'], true);
      expect(
        initial['audioSrc'],
        'https://conch.example/assets/audio/willow-jingle.wav',
      );
      expect(initial['playLatencyMs'], lessThan(1000));
      expect(
        await js(
          'performance.getEntriesByType("resource").filter(r => /^https?:/.test(r.name) && new URL(r.name).origin !== location.origin).length',
        ),
        0,
      );
      expect(initial['muted'], false);
      expect((initial['volume'] as num), greaterThan(0));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 2)),
      );
      final advanced = await js(snapshot) as Map;
      report['advancedPlayback'] = advanced;
      expect(
        (advanced['currentTime'] as num),
        greaterThan((initial['currentTime'] as num)),
      );
      expect(advanced['daily'], isNull);

      await js("window.__conch.switchTo('conch');true");
      expect(await js('window.__memeConchWillow.element.paused'), true);
      const spent =
          r'''(() => {const d=new Date(); const p=n=>String(n).padStart(2,'0');
      const value=JSON.stringify({date:`${d.getFullYear()}-${p(d.getMonth()+1)}-${p(d.getDate())}`,wish:'isolated verification',text:'already spent',reaction:'granted'});
      localStorage.setItem('willow:daily',value);window.__conch.switchTo('willow');return value;})()''';
      final savedSpent = await js(spent);
      await waitJs(playing, seconds: 10);
      report['alreadySpentEntry'] = await js(snapshot);
      expect(await js("localStorage.getItem('willow:daily')"), savedSpent);
      expect(await js('window.__conch.requests.length'), 0);
      final reloaded = Completer<void>();
      final loading = controller.loadingState.listen((state) {
        if (state == LoadingState.navigationCompleted &&
            !reloaded.isCompleted) {
          reloaded.complete();
        }
      });
      // Hold a focus read across navigationCompleted to exercise forced-refresh
      // queuing even when the previously delivered foreground value was true.
      final hostReadGate = Completer<void>();
      final hostReadStarted = Completer<void>();
      nextHostReadGate = hostReadGate;
      nextHostReadStarted = hostReadStarted;
      await tester.pump(const Duration(milliseconds: 300));
      expect(hostReadStarted.isCompleted, true);
      await tester.runAsync(() => controller.reload());
      await tester.runAsync(
        () => reloaded.future.timeout(const Duration(seconds: 25)),
      );
      await loading.cancel();
      hostReadGate.complete();
      await waitJs(playing, seconds: 10);
      report['spentAfterReload'] = await js(snapshot);
      report['reloadedDuringNativeRead'] = true;
      expect(await js("localStorage.getItem('willow:daily')"), savedSpent);
      // A Windows focus change must stop playback without a Flutter callback.
      hostForeground = false;
      await tester.pump(const Duration(milliseconds: 250));
      await waitJs(
        '!window.__memeConchAudio.canPlay && window.__memeConchWillow.element.paused',
        seconds: 10,
      );
      report['background'] = await js(snapshot);
      expect(await js("localStorage.getItem('willow:daily')"), savedSpent);
      hostForeground = true;
      await tester.pump(const Duration(milliseconds: 250));
      await js("window.__conch.switchTo('conch');true");
      await js(
        "document.querySelector('.mute-toggle').click();window.__conch.switchTo('willow');true",
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 1)),
      );
      report['mutedEntry'] = await js(snapshot);
      expect(await js('window.__memeConchWillow.element.paused'), true);
      expect(await js("localStorage.getItem('willow:daily')"), savedSpent);
      await js("document.querySelector('.mute-toggle').click();true");
      // Parent main-tab exit disposes this screen; reentry restores Willow.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: MagicConchScreen())),
      );
      final reentryUntil = DateTime.now().add(const Duration(seconds: 15));
      while (find.byType(Webview).evaluate().isEmpty &&
          DateTime.now().isBefore(reentryUntil)) {
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(find.byType(Webview), findsOneWidget);
      controller = tester.widget<Webview>(find.byType(Webview)).controller;
      await waitJs(playing, seconds: 10);
      report['parentReentry'] = await js(snapshot);
      expect(await js('window.__conch.ui'), 'willow');
      expect(await js("localStorage.getItem('willow:daily')"), savedSpent);
      expect(await js('window.__conch.requests.length'), 0);
      hostMinimized = true;
      await waitJs(
        '!window.__memeConchAudio.canPlay && window.__memeConchWillow.element.paused',
        seconds: 5,
      );
      report['minimized'] = await js(snapshot);
      hostMinimized = false;
      await waitJs('window.__memeConchAudio.canPlay', seconds: 5);
      await js(
        "window.__conch.switchTo('conch');window.__conch.switchTo('willow');true",
      );
      await waitJs(playing, seconds: 5);
      // An owned/tray foreground window is insufficient if the app is hidden.
      hostVisible = false;
      await waitJs(
        '!window.__memeConchAudio.canPlay && window.__memeConchWillow.element.paused',
        seconds: 5,
      );
      report['hiddenOwnedWindow'] = await js(snapshot);
      report['status'] = 'pass';
      final out = Platform.environment['WILLOW_RUNTIME_REPORT'];
      if (out != null) {
        await File(out)
            .writeAsString(const JsonEncoder.withIndent('  ').convert(report));
      }
      // Operational summary only; no web content, cookies, tokens or audio bytes.
      // ignore: avoid_print
      print(
        'WILLOW_RUNTIME playing=${initial['playerState']} timeAdvanced=true unmuted=true quotaUnchanged=true spentEntryPlaying=true backgroundStopped=true muteStopped=true',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !live,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
