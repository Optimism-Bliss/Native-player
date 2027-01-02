import 'dart:ui' show Brightness;

/// Options that only WebView2 on Windows honours.
class WindowsWebviewOptions {
  const WindowsWebviewOptions({
    this.userDataFolder = 'webview_window_WebView2',
    this.denyCameraAndMicrophone = false,
    this.parentWindow = 0,
    this.parentTop = 0,
    this.background,
    this.url,
    this.fallbackUrl,
    this.documentScript,
  });

  /// WebView2 user data folder. A relative path is resolved against the
  /// executable's directory.
  final String userDataFolder;

  /// Deny every camera and microphone permission request the page (or any
  /// frame in it) makes, instead of handing it to Windows, which prompts the
  /// user on the app's behalf.
  ///
  /// The denial is not saved to the shared profile. Requires WebView2 Runtime
  /// 111.0.1661.34 or later; window creation fails on older runtimes when
  /// enabled.
  final bool denyCameraAndMicrophone;

  /// Handle of a window of the application. The browser fills it, below its
  /// first [parentTop] physical pixels, instead of being a window of its own.
  /// The application then says when a page does not load: the browser's own
  /// error page is off.
  final int parentWindow;
  final int parentTop;

  /// 0xRRGGBB, seen until the page is, and under pages without a colour.
  final int? background;

  /// Opened as soon as WebView2 is there, without a round trip through Dart,
  /// with [documentScript] run at the start of every document. What the page
  /// reports waits until [Webview.listen] is called. A browser for the very
  /// same page that the runner opened before the engine was there
  /// (`early_browser.h`) is taken over as it is.
  final String? url;
  final String? documentScript;

  /// Opened instead when the server answers 404 to [url].
  final String? fallbackUrl;

  Map<String, Object?> toMap() => {
        'userDataFolderWindows': userDataFolder,
        'denyCameraAndMicrophone': denyCameraAndMicrophone,
        if (parentWindow != 0) 'parentWindow': parentWindow,
        if (parentWindow != 0) 'parentTop': parentTop,
        if (background != null) 'background': background,
        if (url != null) 'url': url,
        if (fallbackUrl != null) 'fallbackUrl': fallbackUrl,
        if (documentScript != null) 'documentScript': documentScript,
      };
}

/// What the default composer shows in the window's title bar, next to the
/// system window buttons. An application composer receives the same choices
/// in `DWWComposeRequest::title_bar` and may ignore them.
class TitleBarOptions {
  const TitleBarOptions({
    this.showNavigation = true,
    this.showReload = true,
    this.showTitle = true,
    this.showHost = true,
  });

  /// Back and forward buttons.
  final bool showNavigation;

  /// The reload button, which stops the page while it loads.
  final bool showReload;

  /// The page title, or [CreateConfiguration.title] while the page has none.
  final bool showTitle;

  /// The current page's host, for example `example.com`.
  final bool showHost;

  // DWWTitleBarItem in webview_window_composer.h.
  int get _flags =>
      (showNavigation ? 1 : 0) |
      (showReload ? 2 : 0) |
      (showTitle ? 4 : 0) |
      (showHost ? 8 : 0);
}

class CreateConfiguration {
  /// Window size in logical pixels.
  final int windowWidth;
  final int windowHeight;

  /// Position of the window's top-left corner in logical pixels. Used only
  /// with [useWindowPositionAndSize]; otherwise the window is centred.
  final int windowPosX;
  final int windowPosY;

  /// The title of the window. The default composer replaces it with the
  /// page title once the page has one.
  final String title;

  /// What the default composer shows in the title bar. Applications that want
  /// another frame, or none, install a native composer.
  final TitleBarOptions titleBar;

  /// Passed unchanged to the native composer's compose callback, for example
  /// to choose a layout per window. The plugin never interprets it.
  final String? composerArguments;

  /// Place the window at [windowPosX], [windowPosY] instead of centring it.
  final bool useWindowPositionAndSize;
  final bool openMaximized;

  /// Create the window hidden, so nothing is painted until it is shown, for
  /// example through [Webview.nativeWindowHandle].
  ///
  /// On Windows `create` resolves only once WebView2 has started, which can
  /// take seconds on a cold start; a window created visible sits blank that
  /// whole time.
  final bool openHidden;

  /// The initial window appearance on macOS and Windows, applied before the
  /// window is shown. Null follows the system. Linux follows the GTK app theme.
  final Brightness? brightness;

  final WindowsWebviewOptions windows;

  const CreateConfiguration({
    this.windowWidth = 1280,
    this.windowHeight = 720,
    this.windowPosX = 0,
    this.windowPosY = 0,
    this.title = "",
    this.titleBar = const TitleBarOptions(),
    this.composerArguments,
    this.useWindowPositionAndSize = false,
    this.openMaximized = false,
    this.openHidden = false,
    this.brightness,
    this.windows = const WindowsWebviewOptions(),
  });

  factory CreateConfiguration.platform() => const CreateConfiguration();

  Map<String, Object?> toMap() => {
        "windowWidth": windowWidth,
        "windowHeight": windowHeight,
        "windowPosX": windowPosX,
        "windowPosY": windowPosY,
        "title": title,
        "titleBar": titleBar._flags,
        "composerArguments": composerArguments,
        "useWindowPositionAndSize": useWindowPositionAndSize,
        "openMaximized": openMaximized,
        "openHidden": openHidden,
        "brightness": brightness?.index ?? -1,
        ...windows.toMap(),
      };
}
