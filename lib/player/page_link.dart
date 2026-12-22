typedef ProgressCallback = void Function(String key, Duration position, Duration duration);

/// Messages between the player and the page that opened it. The page does
/// every authenticated call (subtitle list and content, progress).
class PageLink {
  PageLink({required this.incoming, required this.send, this.synced = false});

  /// What [parsePlayerMessage] made of the page's messages.
  final Stream<Object> incoming;

  /// The player reports to the server itself (page gave a token): the page only updates its view.
  final bool synced;

  /// Sends an event to `window.TorBoxStrmBridge.event(...)`.
  final Future<void> Function(Map<String, Object?> event) send;

  void progress(String key, Duration position, Duration duration) => send({
    'type': 'progress',
    'key': key,
    'pos': position.inMilliseconds / 1000,
    'dur': duration.inMilliseconds / 1000,
    'synced': synced,
  });

  void closed(String key) => send({'type': 'closed', 'key': key});
}
