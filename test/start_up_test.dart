import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/util/start_up.dart';
import 'package:torbox_strm_player/util/win_windows.dart';

void main() {
  test('elsewhere than on Windows there is no runner to talk to', () async {
    StartUp.mark('dart');
    expect(StartUp.marks, '');
    StartUp.report();
    StartUp.rememberPage(profile: 'p', url: 'u', fallback: 'f', bridge: 'b', script: 's');
    StartUp.forgetPage();
    StartUp.dropPage();
    StartUp.warmUp('p');
    await StartUp.loadPlayer();
    expect(WebWindowNative.appWindow, 0);
    expect(WebWindowNative.captionPixels, 0);
    expect(WebWindowNative.adopt(1), isFalse);
    WebWindowNative.uncover();
  }, skip: Platform.isWindows);
}
