import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meme_searcher/platform/windows_google_page.dart';

void main() {
  testWidgets('Windows Google page adapter smoke test is opt-in', (_) async {
    if (!Platform.isWindows ||
        Platform.environment['MEME_GOOGLE_PAGE_SMOKE'] != '1') {
      return;
    }
    final result = await readWindowsGooglePage(
      Uri.https('www.google.com', '/search', {
        'udm': '2',
        'q': 'Gru\'s Plan 템플릿',
      }),
      '''(() => {
        const body = document.body?.innerText || '';
        if (/unusual traffic|not a robot|recaptcha|비정상적인 트래픽|로봇이 아닙니다/.test(body.toLowerCase())) return {status:'captcha'};
        const visible = [...document.images].some((image) => image.getBoundingClientRect().width > 80 && image.getBoundingClientRect().height > 80);
        return visible ? {status:'results',items:[]} : {status:'empty',items:[]};
      })()''',
    );
    expect(<String>{
      'results',
      'empty',
      'captcha',
      'unreadable',
    }, contains(result['status']));
  });
}
