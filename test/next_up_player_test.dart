import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';

import 'playback_controller_test.dart' show FakeNative;

// apart from next_up_test.dart: widget tests switch real HTTP off for their whole file
void main() {
  QueueItem item(int i) => QueueItem(key: 'e$i', url: Uri.parse('https://s.example/s/ep$i.mkv'), title: 'Tập $i');

  testWidgets('in the player: asked for near the end only, and not after the last episode', (t) async {
    SharedPreferences.setMockInitialValues({});
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    final native = FakeNative(t.binding.defaultBinaryMessenger);
    PlayerHost.shared = await PlayerHost.createMedia3();
    final asked = <Object?>[];
    final c = PlaybackController(
      request: PlayRequest(queue: [item(1), item(2)], index: 0, start: Duration.zero),
      onProgress: (_, _, _) {},
      page: PageLink(incoming: const Stream.empty(), send: (e) async => e['type'] == 'subs' ? asked.add(e['key']) : null),
    );
    await c.init();
    await t.pump(const Duration(milliseconds: 10));
    await native.playTo(1000); // of 50 minutes
    await t.pump(const Duration(seconds: 21));
    expect(asked, ['e1']);
    await native.playTo(2900);
    await t.pump(const Duration(seconds: 41));
    expect(asked, ['e1', 'e2']);
    await c.next();
    await t.pump(const Duration(milliseconds: 10));
    await native.playTo(2900);
    await t.pump(const Duration(seconds: 41));
    expect(asked, ['e1', 'e2', 'e2']);
    await c.dispose();
    await t.pump(const Duration(minutes: 1));
  });
}
