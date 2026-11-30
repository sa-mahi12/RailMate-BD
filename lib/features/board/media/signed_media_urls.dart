/// Short-lived signed URLs for `post-media` objects (P43, migration
/// `20261126000004_p43_post_media_visibility.sql`).
///
/// The bucket is private, so a display URL only exists as a signature minted by
/// the server: `<storage>/object/sign/post-media/<path>?token=...`. Minting is
/// itself an RLS-checked read of `storage.objects`, which is why hiding a post
/// stops new signatures while leaving the stored bytes alone.
///
/// The UI needs those URLs synchronously while building a card, so this cache
/// fills the gap: the repository resolves a batch of object paths once per feed
/// page ([ensure]) and widgets read [urlFor]. A path that was never resolved -
/// a hidden post's media, a failed signing call, or simply a card built before
/// the batch landed - yields null and the card renders no image rather than a
/// dead `/object/public/...` link.
///
/// Pure Dart: no Flutter, no Supabase, no I/O. The transport is injected.
library;

/// Bulk signing transport: object paths in, `path -> absolute URL` out.
///
/// Paths the server refuses (missing object, hidden post) may simply be absent
/// from the result; callers treat an absent key as "no URL".
typedef SignPostMedia = Future<Map<String, String>> Function(
  List<String> paths,
);

/// Caches signed `post-media` URLs for the lifetime of one session.
class SignedMediaUrls {
  SignedMediaUrls({
    required this.sign,
    this.ttl = defaultTtl,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Lifetime requested from the Storage API. Ten minutes is the shortest
  /// window that still covers a slow feed scroll without re-signing per frame.
  static const Duration signatureLifetime = Duration(minutes: 10);

  /// How long a URL is reused before this cache asks for a fresh one. Kept a
  /// minute below [signatureLifetime] so a URL handed to `Image.network` is
  /// still valid when the request actually leaves the device.
  static const Duration defaultTtl = Duration(minutes: 9);

  /// Bulk signing transport (injected; the app passes the Storage API).
  final SignPostMedia sign;
  final DateTime Function() _clock;

  /// Reuse window per cached URL.
  final Duration ttl;

  final Map<String, String> _urls = <String, String>{};
  final Map<String, DateTime> _expiresAt = <String, DateTime>{};

  /// Signing calls currently in flight, so two cards asking for the same path
  /// in the same frame share one request instead of stampeding the API.
  final Map<String, Future<void>> _inFlight = <String, Future<void>>{};

  /// Paths queued in this microtask, flushed as one batch.
  final Set<String> _queue = <String>{};

  /// The flush currently running, if any.
  Future<void>? _queueCall;

  /// Signed URL for [path], or null when it is unknown, blank or expired.
  String? urlFor(String? path) {
    final String? clean = _clean(path);
    if (clean == null) return null;
    final String? url = _urls[clean];
    if (url == null) return null;
    final DateTime? expiry = _expiresAt[clean];
    if (expiry == null || !_clock().isBefore(expiry)) {
      _urls.remove(clean);
      _expiresAt.remove(clean);
      return null;
    }
    return url;
  }

  /// True when [path] has a usable URL right now (test/UI convenience).
  bool hasUrl(String? path) => urlFor(path) != null;

  /// Resolves every path in [paths] that is not cached yet, in one call.
  ///
  /// Never throws: a failed batch leaves those paths unresolved, and the next
  /// [ensure] retries them. Blank and duplicate paths are ignored.
  Future<void> ensure(Iterable<String?> paths) async {
    final Set<String> missing = <String>{};
    final List<Future<void>> pending = <Future<void>>[];
    for (final String? path in paths) {
      final String? clean = _clean(path);
      if (clean == null) continue;
      if (urlFor(clean) != null) continue;
      final Future<void>? running = _inFlight[clean];
      if (running != null) {
        pending.add(running);
        continue;
      }
      missing.add(clean);
    }
    if (missing.isNotEmpty) {
      // Queue instead of firing immediately: several widgets resolving in the
      // same frame (feed page + a card + a permalink) become one API call.
      _queue.addAll(missing);
      _queueCall ??= Future<void>.microtask(_flush);
      pending.add(_queueCall!);
    }
    if (pending.isEmpty) return;
    await Future.wait(pending);
  }

  /// Signs everything queued, repeating while new paths arrive mid-flight.
  Future<void> _flush() async {
    try {
      while (_queue.isNotEmpty) {
        final List<String> batch = _queue.toList(growable: false);
        _queue.clear();
        final Future<void> call = _resolve(batch);
        for (final String path in batch) {
          _inFlight[path] = call;
        }
        await call;
      }
    } finally {
      _queueCall = null;
    }
  }

  /// Drops one path (or everything) - used when a post is edited, hidden or
  /// deleted so a stale signature is never reused.
  void invalidate([String? path]) {
    final String? clean = _clean(path);
    if (clean == null) {
      _urls.clear();
      _expiresAt.clear();
      return;
    }
    _urls.remove(clean);
    _expiresAt.remove(clean);
  }

  Future<void> _resolve(List<String> batch) async {
    try {
      final Map<String, String> signed = await sign(batch);
      final DateTime expiry = _clock().add(ttl);
      for (final MapEntry<String, String> entry in signed.entries) {
        final String? clean = _clean(entry.key);
        final String url = entry.value.trim();
        if (clean == null || url.isEmpty) continue;
        if (!batch.contains(clean)) continue;
        _urls[clean] = url;
        _expiresAt[clean] = expiry;
      }
    } catch (_) {
      // Deliberately silent: the card shows no image and the next feed load
      // retries. Logging here would print object paths for private rows.
    } finally {
      for (final String path in batch) {
        _inFlight.remove(path);
      }
    }
  }

  static String? _clean(String? path) {
    final String value = (path ?? '').trim();
    if (value.isEmpty) return null;
    return value.replaceFirst(RegExp(r'^/+'), '');
  }
}
