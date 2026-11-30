import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/media/signed_media_urls.dart';

/// P43: signed `post-media` URLs.
///
/// The bucket is private once `20261126000004_p43_post_media_visibility` is
/// applied, so a display URL only exists as a signature. These are **unit**
/// tests over injected fakes: no Supabase client, no network, no device.
void main() {
  /// Recording signer. [fail] makes the next call throw; [omit] drops a path.
  ({SignedMediaUrls cache, List<List<String>> calls}) build({
    Map<String, String> Function(List<String> paths)? sign,
    Duration ttl = SignedMediaUrls.defaultTtl,
    DateTime Function()? clock,
  }) {
    final List<List<String>> calls = <List<String>>[];
    final SignedMediaUrls cache = SignedMediaUrls(
      sign: (List<String> paths) async {
        calls.add(List<String>.of(paths));
        if (sign != null) return sign(paths);
        return <String, String>{
          for (final String path in paths)
            path:
                'https://x.test/storage/v1/object/sign/post-media/'
                '$path?token=t',
        };
      },
      ttl: ttl,
      clock: clock,
    );
    return (cache: cache, calls: calls);
  }

  test('an unresolved path has no URL', () {
    final r = build();
    expect(r.cache.urlFor('uid/a.jpg'), isNull);
    expect(r.cache.urlFor(null), isNull);
    expect(r.cache.urlFor('   '), isNull);
    expect(r.calls, isEmpty);
  });

  test('ensure signs a whole page in one call and trims slashes', () async {
    final r = build();
    await r.cache.ensure(<String?>['/uid/a.jpg', 'uid/b.jpg', null, '  ']);

    expect(r.calls, hasLength(1));
    expect(r.calls.single, <String>['uid/a.jpg', 'uid/b.jpg']);
    expect(
      r.cache.urlFor('uid/a.jpg'),
      contains('/object/sign/post-media/uid/a.jpg'),
    );
    expect(r.cache.urlFor('uid/b.jpg'), isNotNull);
  });

  test('a second ensure for cached paths makes no call', () async {
    final r = build();
    await r.cache.ensure(<String?>['uid/a.jpg']);
    await r.cache.ensure(<String?>['uid/a.jpg', 'uid/a.jpg']);

    expect(r.calls, hasLength(1));
  });

  test('a path the server refuses stays unresolved', () async {
    final r = build(
      sign: (List<String> paths) => <String, String>{
        'uid/ok.jpg': 'https://x.test/signed/ok',
      },
    );
    await r.cache.ensure(<String?>['uid/ok.jpg', 'uid/hidden.jpg']);

    expect(r.cache.urlFor('uid/ok.jpg'), 'https://x.test/signed/ok');
    expect(r.cache.urlFor('uid/hidden.jpg'), isNull);
  });

  test('a URL for a path nobody asked for is ignored', () async {
    final r = build(
      sign: (List<String> paths) => <String, String>{
        'uid/a.jpg': 'https://x.test/a',
        'uid/injected.jpg': 'https://x.test/injected',
      },
    );
    await r.cache.ensure(<String?>['uid/a.jpg']);

    expect(r.cache.urlFor('uid/injected.jpg'), isNull);
  });

  test('a failing signer never throws and is retried', () async {
    var attempt = 0;
    final List<List<String>> calls = <List<String>>[];
    final SignedMediaUrls cache = SignedMediaUrls(
      sign: (List<String> paths) async {
        calls.add(List<String>.of(paths));
        attempt += 1;
        if (attempt == 1) throw StateError('network down');
        return <String, String>{'uid/a.jpg': 'https://x.test/a'};
      },
    );

    await cache.ensure(<String?>['uid/a.jpg']);
    expect(cache.urlFor('uid/a.jpg'), isNull);

    await cache.ensure(<String?>['uid/a.jpg']);
    expect(calls, hasLength(2));
    expect(cache.urlFor('uid/a.jpg'), 'https://x.test/a');
  });

  test('concurrent ensures share one signing call', () async {
    final r = build();
    await Future.wait(<Future<void>>[
      r.cache.ensure(<String?>['uid/a.jpg']),
      r.cache.ensure(<String?>['uid/a.jpg']),
      r.cache.ensure(<String?>['uid/b.jpg']),
    ]);

    expect(r.calls, hasLength(1));
    expect(r.cache.urlFor('uid/a.jpg'), isNotNull);
    expect(r.cache.urlFor('uid/b.jpg'), isNotNull);
  });

  test('a URL expires on the cache clock and is signed again', () async {
    var now = DateTime.utc(2026, 11, 30, 12);
    final r = build(ttl: const Duration(minutes: 1), clock: () => now);
    await r.cache.ensure(<String?>['uid/a.jpg']);
    expect(r.cache.urlFor('uid/a.jpg'), isNotNull);

    now = now.add(const Duration(seconds: 30));
    expect(r.cache.urlFor('uid/a.jpg'), isNotNull, reason: 'still fresh');

    now = now.add(const Duration(seconds: 31));
    expect(r.cache.urlFor('uid/a.jpg'), isNull, reason: 'expired');

    await r.cache.ensure(<String?>['uid/a.jpg']);
    expect(r.calls, hasLength(2));
    expect(r.cache.urlFor('uid/a.jpg'), isNotNull);
  });

  test('the reuse window stays shorter than the requested lifetime', () {
    expect(
      SignedMediaUrls.defaultTtl,
      lessThan(SignedMediaUrls.signatureLifetime),
    );
  });

  test('invalidate drops one path or everything', () async {
    final r = build();
    await r.cache.ensure(<String?>['uid/a.jpg', 'uid/b.jpg']);

    r.cache.invalidate('uid/a.jpg');
    expect(r.cache.urlFor('uid/a.jpg'), isNull);
    expect(r.cache.urlFor('uid/b.jpg'), isNotNull);

    r.cache.invalidate();
    expect(r.cache.urlFor('uid/b.jpg'), isNull);
  });
}
