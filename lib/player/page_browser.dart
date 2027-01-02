import '../bridge.dart';

/// The web page opened beside the player to pick a film: everything the page can do (home, library, search, explore, a
/// film's own page), and ▶ there hands the film to whoever asked instead of opening a player.
/// Windows, where the page is a native window that can leave the app's one (WebWindowNative): one page, so one pick at a
/// time.
abstract class PageBrowser {
  /// The page is loaded and can be shown.
  bool get available;

  /// Opens the page in a window of its own; [what] tells the viewer what the film is for ("ô 2"). [onPicked] is called
  /// for every ▶ until [end]; [onClosed] when that window is gone without [end].
  void begin(String what, void Function(PlayRequest request) onPicked, void Function() onClosed);

  /// The page goes back to where it was.
  void end();
}
