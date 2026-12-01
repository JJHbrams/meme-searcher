import 'package:flutter/services.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

const windowsWebViewAdditionalArguments =
    '--autoplay-policy=no-user-gesture-required';

/// Both headless collection and Magical Conch use the process-wide WebView2
/// environment. If a controller already owns it, its matching initialization
/// is retained rather than treating that normal overlap as a failure.
Future<void> initializeWindowsWebViewEnvironment() async {
  try {
    await WebviewController.initializeEnvironment(
      additionalArguments: windowsWebViewAdditionalArguments,
    );
  } on PlatformException catch (error) {
    // The plugin deliberately rejects environment reconfiguration while a
    // controller is alive. That controller already owns the shared runtime.
    if (error.code != 'environment_already_initialized') rethrow;
  }
}
