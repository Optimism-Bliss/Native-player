import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/player/picture_tuning.dart';

void main() {
  test('Anime4K only for SDR up to Full HD', () {
    List<String> at(Sharpen s, int w, int h, {bool hdr = false}) => s.shadersFor(width: w, height: h, hdr: hdr);
    expect(at(Sharpen.anime, 1920, 1080), hasLength(6));
    expect(at(Sharpen.animeLight, 1280, 720), hasLength(3));
    expect(at(Sharpen.animeStrong, 3840, 2160), isEmpty);
    expect(at(Sharpen.anime, 1920, 1080, hdr: true), isEmpty);
    expect(at(Sharpen.anime, 0, 0), isEmpty, reason: 'no film yet');
    expect(at(Sharpen.film, 1280, 720), isEmpty);
    expect(at(Sharpen.off, 1280, 720), isEmpty);
  });

  test('every shader named is in the app, with its licence', () {
    for (final f in {...Sharpen.allShaders, 'LICENSE'}) {
      expect(File('assets/anime4k/$f').existsSync(), true, reason: f);
    }
  });

  test('kept per show; back to normal leaves nothing behind', () async {
    SharedPreferences.setMockInitialValues({'picture:hong': '[1', 'picture:la': '{"s":"moi","b":900}'});
    await const PictureTuning(sharpen: Sharpen.anime, contrast: 8).save('bo-a');
    final a = await PictureTuning.load('bo-a');
    expect((a.sharpen, a.brightness, a.contrast, a.saturation), (Sharpen.anime, 0, 8, 0));
    expect((await PictureTuning.load('bo-b')).isDefault, true);
    expect((await PictureTuning.load('hong')).isDefault, true);
    final odd = await PictureTuning.load('la');
    expect((odd.sharpen, odd.brightness), (Sharpen.off, PictureTuning.range));
    // "off" for one show is a choice too: the setting for all may be on
    expect(const PictureTuning(sharpen: Sharpen.off).isDefault, false);
    await const PictureTuning().save('bo-a');
    expect((await SharedPreferences.getInstance()).getKeys().contains('picture:bo-a'), false);
  });
}
