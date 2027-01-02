# Vendored packages

| Package | Source | Changes |
| --- | --- | --- |
| `media_kit`, `media_kit_libs_video`, `media_kit_libs_{android,ios,macos}_video`, `media_kit_libs_windows_video`, `media_kit_libs_linux` | [DonutWare/media-kit](https://github.com/DonutWare/media-kit) at `05033ed3c7c538b58dfbbd4c29d6dc0479ce7dec` (fork of [media-kit/media-kit](https://github.com/media-kit/media-kit), MIT) | `media_kit` `lib/src/player/native/player/real.dart`: `eof-reached` is ignored while the video output changes renderer (`_betweenRenderers`; iOS PiP turns `vid` off for a moment, and mpv then reports the end of a film without sound). The others: none |
| `media_kit_video` | same commit | `setPadAspect` / `setOutputSize`; Linux texture fix in `linux/texture_gl.cc`; iOS Picture in Picture (`ios/…/plugin/pip`, `VideoOutput.setSoftware`, `SmallPicture.swift`) and pictures put on the screen by mpv itself (`plugin/picture`, `layer_video_controller.dart`, for the libmpv of `tool/ios_mpv`); Windows: size changes, renderer choice and clean-up in `windows/`; Picture in Picture after media-kit's MIT pull requests [#1410](https://github.com/media-kit/media-kit/pull/1410) and [#1462](https://github.com/media-kit/media-kit/pull/1462) |
| `desktop_webview_window` | [0.4.3 from pub.dev](https://pub.dev/packages/desktop_webview_window) ([MixinNetwork/flutter-plugins](https://github.com/MixinNetwork/flutter-plugins), Apache-2.0), without `doc`, `example`, `test`, `tool` | Windows only: the browser can lie in a window of the app (`parentWindow`), opens its first page and runs the scripts without a round trip through Dart (`url`, `documentScript`, `fallbackUrl`, `Webview.listen`), can be opened by the runner before the engine is there (`early_browser.h`), tells how far it is (`dww_on_progress`), keeps a background colour of its own, does not search the network for a proxy; no error page of the browser inside the app's window |

Kept here so builds do not depend on the fork repository. The prebuilt libmpv / ANGLE binaries are still
downloaded at build time from the media-kit releases (`media-kit/libmpv-android-video-build`, etc.).
Licenses: see each package's `LICENSE`.
