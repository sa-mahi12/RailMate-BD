import 'dart:typed_data';

import 'package:url_launcher/url_launcher.dart';

import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

import '../core/supabase/supabase_client.dart';
import '../features/ai/key/byok_vault.dart';
import '../features/auth/auth_repository.dart';
import '../features/auth/auth_state.dart';
import '../features/auth/phone/phone_auth_repository.dart';
import '../features/auth/phone/phone_state.dart';
import '../features/auth/supabase_auth_client.dart';
import '../features/auth/telegram/telegram_verification_client.dart';
import '../features/auth/telegram/telegram_verification_state.dart';
import '../features/auth/username/username_availability.dart';
import '../features/board/comments/comment.dart';
import '../features/board/list/cursor_page.dart';
import '../features/board/media/post_attachment.dart';
import '../features/board/media/signed_media_urls.dart';
import '../features/board/post/post.dart';
import '../features/board/post/hidden_posts_screen.dart' show HiddenPost;
import '../features/board/post/post_media_cleanup.dart';
import '../features/moderation/moderation_service.dart';
import '../features/admin/staff_admin_service.dart';
import '../features/board/post/post_feed_state.dart';
import '../features/board/profile/public_profile.dart';
import '../features/board/ratings/rating.dart';
import '../features/board/reactions/reaction.dart';
import '../features/booking/seat_ui/seat_selection_state.dart' show SeatFetcher;
import '../features/bookings/booking_history.dart';
import '../features/graphql/graphql_client.dart';
import '../features/search/models/station.dart';
import '../features/search/models/trip.dart';
import '../features/search/search_repository.dart';
import '../features/search/seat_inventory.dart';

/// F02 — application dependency composition (RailMate BD).
///
/// Single place where the running app binds feature slices to the hosted
/// backend. Constructed ONCE in `main.dart` after real
/// `Supabase.initialize` succeeds; every tab/screen receives closures or
/// state built from here — no screen constructs its own backend client.
///
/// Rules:
/// * Publishable (anon) key only; the service-role key never enters this
///   file, the app, or any test.
/// * Only the coordinator edits this file (workers request new closures via
///   their handoffs with exact code). This prevents shared-file contention.
/// * Failures from these closures are genuine backend errors surfaced by the
///   screens' normal error paths — never silent fallbacks, never fake rows.
class AppDependencies {
  /// Authenticated Supabase client from `Supabase.initialize`.
  ///
  /// Null only in [AppDependencies.test] (a real client starts background
  /// timers that break widget tests); backend closures throw [StateError]
  /// instead of touching the network when null.
  final SupabaseClient? client;

  /// Session state (restored once in `main.dart`).
  final AuthState auth;

  /// Hosted trip search (REST; GraphQL-first arrives with F04).
  final SearchApi searchApi;

  /// Read-only pg_graphql station client.
  final StationGraphqlClient graphql;

  /// Phone-OTP lane state (teacher final gate). Production composes the real
  /// [SupabasePhoneOtpClient] adapter; only tests inject the fake.
  final PhoneState phoneState;

  /// P41 Telegram contact verification (phone lane alternative to SMS).
  /// Production composes the real Edge-Function client and opens the t.me
  /// deep link; only tests inject the in-memory fake.
  final TelegramVerificationState telegramVerification;

  /// P43 staff moderation and user-safety calls (RPC only; null when a host
  /// or widget test did not inject one). The console stays behind
  /// [StaffGate], and every call is re-authorised on the server.
  final ModerationService? moderation;

  /// P44 staff role administration (RPC only). Null on hosts that did not
  /// inject one; the screen is still behind [StaffGate] and `roles_manage`.
  final StaffAdminService? staffAdmin;

  AppDependencies({
    this.client,
    required this.auth,
    required this.searchApi,
    required this.graphql,
    required this.phoneState,
    required this.telegramVerification,
    this.moderation,
    this.staffAdmin,
  }) {
    telegramVerification.bindAuth(auth);
  }

  /// Production composition. Call only after
  /// `SupabaseBootstrap.instance.initialize(connect: supabaseConnect)`
  /// reports ready.
  factory AppDependencies.create() {
    final SupabaseClient client = Supabase.instance.client;
    final AppConfigParts parts = AppConfigParts.current();
    return AppDependencies(
      client: client,
      auth: AuthState(repository: AuthRepository(client: SupabaseAuthClient())),
      searchApi: SupabaseSearchApi(client),
      graphql: StationGraphqlClient(
        supabaseUrl: parts.url,
        anonKey: parts.anonKey,
      ),
      // Real adapter: `updateUser(phone:)` + `verifyOTP(phoneChange)` when a
      // session exists, `signInWithOtp` + SMS OTP otherwise. Never the fake.
      phoneState: PhoneState(
        repository: PhoneAuthRepository(
          client: SupabasePhoneOtpClient(supabase: client),
        ),
      ),
      // P41: phone verification through Telegram contact sharing. The bot
      // username and token live only in hosted Edge Function secrets.
      moderation: SupabaseModerationService(client),
      staffAdmin: SupabaseStaffAdminService(client),
      telegramVerification: TelegramVerificationState(
        client: SupabaseTelegramVerificationClient(supabase: client),
        openLink: (String url) async {
          final Uri uri = Uri.tryParse(url) ?? Uri();
          if (!uri.hasScheme) {
            throw StateError('Invalid verification link');
          }
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        },
      ),
    );
  }

  /// Test composition: no `Supabase.initialize` needed. [client] defaults
  /// to an unconnected instance (queries fail fast — tests assert error
  /// paths or inject slice-level fakes, never real rows). [phoneState]
  /// defaults to the in-memory fake so widget tests never touch SMS.
  factory AppDependencies.test({
    required AuthState auth,
    required SearchApi searchApi,
    SupabaseClient? client,
    StationGraphqlClient? graphql,
    PhoneState? phoneState,
    TelegramVerificationState? telegramVerification,
  }) {
    return AppDependencies(
      client: client,
      auth: auth,
      searchApi: searchApi,
      graphql:
          graphql ??
          const StationGraphqlClient(
            supabaseUrl: 'http://localhost:54321',
            anonKey: 'test-anon-key',
          ),
      phoneState:
          phoneState ??
          PhoneState(
            repository: PhoneAuthRepository(client: FakePhoneOtpClient()),
          ),
      telegramVerification:
          telegramVerification ??
          TelegramVerificationState(
            client: DemoTelegramVerificationClient(),
            openLink: (String url) async {},
          ),
    );
  }

  // ------------------------------------------------------------------
  // Seats (F02; availability rule extended by F06).
  // ------------------------------------------------------------------

  /// Backend client or a [StateError] when this is a client-less test
  /// composition.
  SupabaseClient get _backend {
    final SupabaseClient? backend = client;
    if (backend == null) {
      throw StateError('No backend client in this composition.');
    }
    return backend;
  }

  // ------------------------------------------------------------------
  // Board media (P43): the `post-media` bucket is private, so display URLs
  // are short-lived signatures rather than `/object/public/...` links.
  // ------------------------------------------------------------------

  late final SignedMediaUrls _mediaUrls = SignedMediaUrls(sign: _signPostMedia);

  /// Bulk-signs object paths through the Storage API.
  ///
  /// Minting a signature is an RLS-checked read of `storage.objects`, so the
  /// server itself refuses a hidden or removed post's media; a refused path is
  /// simply absent from the result and renders as no image.
  Future<Map<String, String>> _signPostMedia(List<String> paths) async {
    if (paths.isEmpty) return const <String, String>{};
    final List<SignedUrlResult> results = await _backend.storage
        .from('post-media')
        .createSignedUrlsResult(
          paths,
          SignedMediaUrls.signatureLifetime.inSeconds,
        )
        .timeout(const Duration(seconds: 20));
    final Map<String, String> urls = <String, String>{};
    for (final SignedUrlResult result in results) {
      if (result is SignedUrlSuccess) {
        final String url = result.signedUrl.trim();
        if (url.isNotEmpty) urls[result.path] = url;
      }
    }
    return urls;
  }

  /// Every object path a post displays: the attachment rows plus the legacy
  /// single-image column.
  static List<String> mediaPathsOf(Iterable<Post> posts) {
    final List<String> paths = <String>[];
    for (final Post post in posts) {
      final String? legacy = post.imagePath?.trim();
      if (legacy != null && legacy.isNotEmpty) paths.add(legacy);
      for (final PostAttachment attachment in post.attachments) {
        final String? path = attachment.storagePath?.trim();
        if (path != null && path.isNotEmpty) paths.add(path);
      }
    }
    return paths;
  }

  /// Live seat inventory for one trip (read-only).
  SeatFetcher get seatFetcher =>
      (String tripId) => fetchTripSeats(_backend, tripId);

  /// Read-only trip lookup by id (public timetable row).
  ///
  /// Returns null when the trip does not exist; transport failures throw so
  /// callers never mistake a failure for "no such trip".
  Future<Trip?> fetchTripById(String tripId) async {
    final row = await _backend
        .from('trips')
        .select()
        .eq('id', tripId)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));
    if (row == null) return null;
    return Trip.fromMap(Map<String, dynamic>.from(row));
  }

  /// Read-only station lookup by id (public station catalog row).
  Future<Station?> fetchStationById(String stationId) async {
    final row = await _backend
        .from('stations')
        .select()
        .eq('id', stationId)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));
    if (row == null) return null;
    return Station.fromMap(Map<String, dynamic>.from(row));
  }

  /// Seat labels held by one booking, in seat order (public `trip_seats`
  /// read; the row carries `booking_id` only for that booking's seats).
  Future<List<String>> fetchBookingSeatCodes(String bookingId) async {
    final rows = await _backend
        .from('trip_seats')
        .select('seat_code')
        .eq('booking_id', bookingId)
        .timeout(const Duration(seconds: 15));
    final codes = <String>[
      for (final row in rows as List)
        (Map<String, dynamic>.from(row as Map)['seat_code'] ?? '').toString(),
    ].where((String code) => code.isNotEmpty).toList();
    codes.sort();
    return codes;
  }

  // ------------------------------------------------------------------
  // Journey Board: feed / posts / storage (F02; reactions/ratings in F13).
  // ------------------------------------------------------------------

  /// Newest-first board window.
  Future<List<Post>> fetchBoardPosts({
    int limit = PostFeedState.defaultLimit,
  }) async {
    final rows = await _backend
        .from('posts')
        .select(_postSelect)
        .order('created_at', ascending: false)
        .order('id', ascending: false)
        .limit(limit)
        .timeout(const Duration(seconds: 15));
    return _hydratePosts(rows);
  }

  /// Embedded attachment collection + safe author identity selection (P42).
  static const String _postSelect = '*, post_attachments(*)';

  /// Parses post rows, then attaches safe public author cards in one extra
  /// query (`public_profile_cards`), so the feed never exposes `profiles`.
  Future<List<Post>> _hydratePosts(Object? rows) async {
    final List<Post> posts = <Post>[
      for (final Object? row in (rows as List))
        Post.fromMap(Map<String, dynamic>.from(row as Map)),
    ];
    if (posts.isEmpty) return posts;
    final Map<String, PublicProfile> authors = await fetchPublicProfiles(
      posts
          .map((Post p) => p.userId)
          .where((String id) => id.isNotEmpty)
          .toSet(),
    );
    final List<Post> hydrated = <Post>[
      for (final Post post in posts)
        post.author == null ? post.withAuthor(authors[post.userId]) : post,
    ];
    // Sign this page's media before the cards are built, so `boardImageUrl`
    // can answer synchronously. A refused path (hidden post) is simply absent.
    await _mediaUrls.ensure(mediaPathsOf(hydrated));
    return hydrated;
  }

  /// Safe public author cards for [userIds] (never the `profiles` table).
  Future<Map<String, PublicProfile>> fetchPublicProfiles(
    Set<String> userIds,
  ) async {
    final List<String> ids = userIds
        .map((String id) => id.trim())
        .where((String id) => id.isNotEmpty)
        .toList();
    if (ids.isEmpty) return const <String, PublicProfile>{};
    final rows = await _backend
        .from('public_profile_cards')
        .select()
        .inFilter('id', ids)
        .timeout(const Duration(seconds: 15));
    final Map<String, PublicProfile> cards = <String, PublicProfile>{};
    for (final Object? row in (rows as List)) {
      final PublicProfile card = PublicProfile.fromMap(
        Map<String, dynamic>.from(row as Map),
      );
      if (card.id.isNotEmpty) cards[card.id] = card;
    }
    return cards;
  }

  /// One safe public author card, or null when the account has no profile.
  Future<PublicProfile?> fetchPublicProfile(String userId) async {
    final Map<String, PublicProfile> cards = await fetchPublicProfiles(<String>{
      userId,
    });
    return cards[userId];
  }

  /// Newest-first public posts by one author (public profile page).
  Future<List<Post>> fetchBoardPostsByAuthor(
    String userId, {
    int limit = 20,
  }) async {
    final rows = await _backend
        .from('posts')
        .select(_postSelect)
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .order('id', ascending: false)
        .limit(limit)
        .timeout(const Duration(seconds: 15));
    return _hydratePosts(rows);
  }

  /// One post by id with attachments and author (permalink/deep-link view).
  /// Returns null when the row does not exist or was deleted.
  Future<Post?> fetchBoardPostById(String postId) async {
    final row = await _backend
        .from('posts')
        .select(_postSelect)
        .eq('id', postId)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));
    if (row == null) return null;
    final List<Post> hydrated = await _hydratePosts(<Object?>[row]);
    return hydrated.isEmpty ? null : hydrated.first;
  }

  /// Keyset board page for cursor pagination (F13b, 5/page via the feed
  /// paginator): rows strictly older than [before] on (`created_at`, `id`)
  /// newest-first; null [before] reads the first page. Failures propagate
  /// so the feed shows its honest page-error Retry tile.
  Future<List<Post>> fetchBoardPostPage({
    required int limit,
    PageCursor? before,
  }) async {
    var query = _backend.from('posts').select(_postSelect);
    final PageCursor? cursor = before;
    if (cursor != null) {
      final String ts = cursor.createdAt.toUtc().toIso8601String();
      query = query.or(
        'created_at.lt.$ts,and(created_at.eq.$ts,id.lt.${cursor.id})',
      );
    }
    final rows = await query
        .order('created_at', ascending: false)
        .order('id', ascending: false)
        .limit(limit)
        .timeout(const Duration(seconds: 15));
    return _hydratePosts(rows);
  }

  /// P43: hides one post for the signed-in reader only.
  ///
  /// The row is the reader's own preference (`post_hides` RLS); the author is
  /// never told and no counter exists. The posts read policy then excludes it
  /// for this account everywhere, so no client-side filtering is needed.
  /// Upsert-ignore makes a repeat hide (another device that has not refreshed
  /// yet) a success instead of a duplicate-key error.
  Future<void> hideBoardPost(String postId) async {
    final String? uid = _backend.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) {
      throw StateError('Sign in to hide a post.');
    }
    await _backend
        .from('post_hides')
        .upsert(<String, dynamic>{
          'user_id': uid,
          'post_id': postId,
        }, ignoreDuplicates: true)
        .timeout(const Duration(seconds: 15));
  }

  /// Undo [hideBoardPost]: deletes the caller's own hide row.
  Future<void> unhideBoardPost(String postId) async {
    final String? uid = _backend.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) {
      throw StateError('Sign in to change your hidden posts.');
    }
    await _backend
        .from('post_hides')
        .delete()
        .eq('user_id', uid)
        .eq('post_id', postId)
        .timeout(const Duration(seconds: 15));
  }

  /// The caller's hidden posts, newest hide first (`my_hidden_posts()`).
  Future<List<HiddenPost>> fetchHiddenPosts() async {
    final Object? raw = await _backend
        .rpc('my_hidden_posts')
        .timeout(const Duration(seconds: 15));
    final List<dynamic> rows = raw is List ? raw : const <dynamic>[];
    return <HiddenPost>[
      for (final dynamic row in rows)
        HiddenPost.fromMap(Map<String, dynamic>.from(row as Map)),
    ];
  }

  /// Authenticated post insert (RLS: own `user_id` only).
  Future<Post> createBoardPost({
    required String userId,
    required String body,
  }) async {
    final Post draft = Post.draft(userId: userId, body: body);
    final row = await _backend
        .from('posts')
        .insert(draft.toInsertMap())
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    return Post.fromMap(Map<String, dynamic>.from(row as Map));
  }

  /// P43: updates the body of an own post and returns the hydrated row.
  ///
  /// `edited_at` is never sent: the server trigger stamps it only when the
  /// content actually changed.
  Future<Post> updateBoardPost({
    required String postId,
    required String body,
  }) async {
    final Object row = await _backend
        .from('posts')
        .update(<String, dynamic>{'body': body.trim()})
        .eq('id', postId)
        .select(_postSelect)
        .single()
        .timeout(const Duration(seconds: 15));
    final List<Post> hydrated = await _hydratePosts(<Object?>[row]);
    return hydrated.single;
  }

  /// P43: inserts an attachment row at an explicit position.
  Future<PostAttachment> insertBoardAttachmentAt({
    required PostAttachment row,
    required int position,
  }) async {
    final Object inserted = await _backend
        .from('post_attachments')
        .insert(<String, dynamic>{...row.toInsertMap(), 'position': position})
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    return PostAttachment.fromMap(Map<String, dynamic>.from(inserted as Map));
  }

  /// P43: atomically reorders one post's attachments (ownership-checked RPC).
  Future<void> reorderBoardAttachments({
    required String postId,
    required List<String> attachmentIds,
  }) {
    return _backend
        .rpc(
          'reorder_post_attachments',
          params: <String, dynamic>{
            'p_post_id': postId,
            'p_ids': attachmentIds,
          },
        )
        .timeout(const Duration(seconds: 15));
  }

  /// P43: writes a retryable Storage cleanup row before a post is deleted.
  Future<PostMediaCleanup> enqueueBoardMediaCleanup(
    PostMediaCleanup row,
  ) async {
    final Object stored = await _backend
        .from('post_media_cleanup')
        .upsert(row.toInsertMap(), onConflict: 'owner_id,post_id,storage_path')
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    return PostMediaCleanup.fromMap(Map<String, dynamic>.from(stored as Map));
  }

  /// P43: pending Storage deletes for the signed-in owner.
  Future<List<PostMediaCleanup>> fetchPendingBoardMediaCleanup() async {
    final Object rows = await _backend
        .from('post_media_cleanup')
        .select()
        .eq('status', 'pending')
        .order('created_at')
        .timeout(const Duration(seconds: 15));
    return <PostMediaCleanup>[
      for (final Object? row in (rows as List<Object?>))
        PostMediaCleanup.fromMap(Map<String, dynamic>.from(row as Map)),
    ];
  }

  /// P43: moves a cleanup row from pending to done (or records a failure).
  Future<void> updateBoardMediaCleanup({
    required String cleanupId,
    required MediaCleanupStatus status,
    int attemptsDelta = 0,
    String? lastError,
  }) async {
    final Object? current = await _backend
        .from('post_media_cleanup')
        .select('attempts')
        .eq('id', cleanupId)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));
    final int attempts =
        ((current as Map<String, dynamic>?)?['attempts'] as num?)?.toInt() ?? 0;
    await _backend
        .from('post_media_cleanup')
        .update(<String, dynamic>{
          'status': status.dbValue,
          'attempts': attempts + attemptsDelta,
          'last_error': ?lastError,
        })
        .eq('id', cleanupId)
        .timeout(const Duration(seconds: 15));
  }

  /// P43: true when the post row still exists (cleanup decides whether the
  /// queued object is an orphan or belongs to a post that failed to delete).
  Future<bool> boardPostExists(String postId) async {
    final Object? row = await _backend
        .from('posts')
        .select('id')
        .eq('id', postId)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));
    return row != null;
  }

  /// Uploads board image bytes to the owned `post-media` path.
  Future<void> uploadBoardImage(String path, List<int> bytes) {
    return _backend.storage
        .from('post-media')
        .uploadBinary(
          path,
          Uint8List.fromList(bytes),
          fileOptions: const FileOptions(upsert: false),
        )
        .timeout(const Duration(seconds: 30));
  }

  /// Best-effort orphan object delete.
  Future<void> deleteBoardObject(String path) {
    return _backend.storage
        .from('post-media')
        .remove(<String>[path])
        .timeout(const Duration(seconds: 30));
  }

  /// P42: uploads one attachment with its declared MIME type. The bucket
  /// enforces a size + MIME allowlist, so the content type must be real.
  Future<void> uploadBoardAttachment(
    String path,
    List<int> bytes,
    String contentType,
  ) {
    return _backend.storage
        .from('post-media')
        .uploadBinary(
          path,
          Uint8List.fromList(bytes),
          fileOptions: FileOptions(contentType: contentType, upsert: false),
        )
        .timeout(const Duration(seconds: 60));
  }

  /// P42: inserts one `public.post_attachments` row (RLS: own post only).
  Future<PostAttachment> insertBoardAttachment(PostAttachment row) async {
    final inserted = await _backend
        .from('post_attachments')
        .insert(row.toInsertMap())
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    return PostAttachment.fromMap(Map<String, dynamic>.from(inserted as Map));
  }

  /// P42: deletes one attachment row (own rows only).
  Future<void> deleteBoardAttachment(String attachmentId) {
    return _backend
        .from('post_attachments')
        .delete()
        .eq('id', attachmentId)
        .timeout(const Duration(seconds: 15));
  }

  /// P42: reports one post (one report per reporter, own row only).
  Future<void> reportBoardPost({
    required String postId,
    required String reporterId,
    required String reason,
    String? details,
  }) {
    return _backend
        .from('post_reports')
        .upsert(<String, dynamic>{
          'post_id': postId,
          'reporter_id': reporterId,
          'reason': reason,
          if (details != null && details.trim().isNotEmpty)
            'details': details.trim(),
        }, onConflict: 'post_id,reporter_id')
        .timeout(const Duration(seconds: 15));
  }

  /// P42: reports one public profile (never yourself; own row only).
  Future<void> reportBoardUser({
    required String reportedUserId,
    required String reporterId,
    required String reason,
    String? details,
  }) {
    return _backend
        .from('user_reports')
        .upsert(<String, dynamic>{
          'reported_user_id': reportedUserId,
          'reporter_id': reporterId,
          'reason': reason,
          if (details != null && details.trim().isNotEmpty)
            'details': details.trim(),
        }, onConflict: 'reported_user_id,reporter_id')
        .timeout(const Duration(seconds: 15));
  }

  /// Display URL for one uploaded attachment object, or null while unresolved.
  ///
  /// Same source as [boardImageUrl]: the signature the post load obtained for
  /// this path. Video/file attachments use it too, which is why the bucket
  /// being private does not change what the card can show - only how long the
  /// link lives (the signature lifetime).
  String? boardAttachmentUrl(String? storagePath) =>
      _mediaUrls.urlFor(storagePath);

  /// Orphan post-row delete (RLS: own rows only).
  Future<void> deleteBoardPost(String postId) {
    return _backend
        .from('posts')
        .delete()
        .eq('id', postId)
        .timeout(const Duration(seconds: 15));
  }

  // ------------------------------------------------------------------
  // Board reactions + ratings data path (F13). Tables + RLS
  // (`post_reactions` / `post_ratings`) are live in the hosted schema;
  // the feed UI renders them in a later packet — these closures are the
  // production fetch/upsert/delete path its state objects will consume.
  // ------------------------------------------------------------------

  /// All reactions for one post (RLS: public read).
  Future<List<PostReaction>> fetchBoardReactions(String postId) async {
    final rows = await _backend
        .from('post_reactions')
        .select()
        .eq('post_id', postId)
        .timeout(const Duration(seconds: 15));
    return (rows as List)
        .map(
          (row) => PostReaction.fromMap(Map<String, dynamic>.from(row as Map)),
        )
        .toList();
  }

  /// Upserts one user's reaction on a post (RLS: own rows only).
  Future<void> upsertBoardReaction({
    required String postId,
    required String userId,
    required ReactionValue reaction,
  }) {
    return _backend
        .from('post_reactions')
        .upsert(
          PostReaction(
            postId: postId,
            userId: userId,
            reaction: reaction,
          ).toUpsertMap(),
        )
        .timeout(const Duration(seconds: 15));
  }

  /// Removes one user's reaction (RLS: own rows only).
  Future<void> deleteBoardReaction({
    required String postId,
    required String userId,
  }) {
    return _backend
        .from('post_reactions')
        .delete()
        .eq('post_id', postId)
        .eq('user_id', userId)
        .timeout(const Duration(seconds: 15));
  }

  /// All ratings for one post (RLS: public read).
  Future<List<PostRating>> fetchBoardRatings(String postId) async {
    final rows = await _backend
        .from('post_ratings')
        .select()
        .eq('post_id', postId)
        .timeout(const Duration(seconds: 15));
    return (rows as List)
        .map((row) => PostRating.fromMap(Map<String, dynamic>.from(row as Map)))
        .toList();
  }

  /// Upserts one user's star rating (RLS: own rows only).
  Future<void> upsertBoardRating({
    required String postId,
    required String userId,
    required int stars,
  }) {
    return _backend
        .from('post_ratings')
        .upsert(
          PostRating.create(
            postId: postId,
            userId: userId,
            stars: stars,
          ).toUpsertMap(),
        )
        .timeout(const Duration(seconds: 15));
  }

  /// Removes one user's rating (RLS: own rows only).
  Future<void> deleteBoardRating({
    required String postId,
    required String userId,
  }) {
    return _backend
        .from('post_ratings')
        .delete()
        .eq('post_id', postId)
        .eq('user_id', userId)
        .timeout(const Duration(seconds: 15));
  }

  /// Persists the uploaded image object path onto a board post row
  /// (F11 link step; RLS: own rows only).
  Future<Post> updateBoardPostImage({
    required String postId,
    required String imagePath,
  }) async {
    final row = await _backend
        .from('posts')
        .update(<String, String>{'image_path': imagePath})
        .eq('id', postId)
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    // The composer shows the row it just linked, so resolve its signature now
    // instead of leaving the photo blank until the next feed load.
    await ensureBoardImage(imagePath);
    return Post.fromMap(Map<String, dynamic>.from(row as Map));
  }

  /// Display URL for a board image, or null while it is unresolved.
  ///
  /// P43 made `post-media` private (`20261126000004_p43_post_media_visibility`),
  /// so there is no public object URL any more: the value comes from
  /// [SignedMediaUrls], filled by the load that produced the post. A hidden or
  /// removed post's media is never signed by the server, so the card simply
  /// shows no image - exactly the behaviour we want.
  String? boardImageUrl(String? imagePath) => _mediaUrls.urlFor(imagePath);

  /// Resolves one board image ahead of rendering (compose preview, my posts,
  /// realtime insert) without waiting for the next feed load.
  Future<void> ensureBoardImage(String? imagePath) =>
      _mediaUrls.ensure(<String?>[imagePath]);

  /// Drops a cached signature - after an edit, delete or moderation action.
  void forgetBoardImage([String? imagePath]) =>
      _mediaUrls.invalidate(imagePath);

  /// Live username availability against `public.usernames` (RLS: public
  /// read). Feeds the register screen's availability field (F03 follow-up).
  Future<UsernameAvailability> checkUsername(String raw) {
    return UsernameAvailabilityChecker(
      existsQuery: (String normalized) async {
        final rows = await _backend
            .from('usernames')
            .select('username')
            .eq('username', normalized)
            .limit(1)
            .timeout(const Duration(seconds: 15));
        return (rows as List).isNotEmpty;
      },
    ).check(raw);
  }

  /// Register-screen availability checker for this composition.
  ///
  /// Null when there is no backend client (tests/offline): the field then
  /// keeps its format-only gate and the server unique constraint remains the
  /// final arbiter. Every signup entry point (gate, welcome, login, routes)
  /// uses this same checker so live availability is never silently dropped.
  UsernameAvailabilityChecker? get usernameChecker {
    if (client == null) return null;
    return UsernameAvailabilityChecker(
      existsQuery: (String normalized) async {
        final UsernameAvailability verdict = await checkUsername(normalized);
        if (verdict == UsernameAvailability.available) return false;
        if (verdict == UsernameAvailability.taken) return true;
        throw StateError('Username check inconclusive ($verdict).');
      },
    );
  }

  /// Newest-first comments for one post, with safe public author cards.
  ///
  /// One extra bulk query on `public_profile_cards` (never `profiles`), so a
  /// comment author reads the same display name/handle as the post card. An
  /// author with no public card stays unresolved and the UI prints "Traveller"
  /// rather than a uuid.
  Future<List<Comment>> fetchComments({required String postId}) async {
    final rows = await _backend
        .from('post_comments')
        .select()
        .eq('post_id', postId)
        .order('created_at', ascending: false)
        .order('id', ascending: false)
        .timeout(const Duration(seconds: 15));
    final List<Comment> comments = <Comment>[
      for (final Object? row in (rows as List))
        Comment.fromMap(Map<String, dynamic>.from(row as Map)),
    ];
    if (comments.isEmpty) return comments;
    final Map<String, PublicProfile> authors = await fetchPublicProfiles(
      comments.map((Comment c) => c.userId).toSet(),
    );
    return <Comment>[
      for (final Comment comment in comments)
        comment.author == null
            ? comment.withAuthor(authors[comment.userId])
            : comment,
    ];
  }

  /// Authenticated comment insert (RLS: own `user_id` only).
  Future<Comment> addCommentRow({
    required String postId,
    required String userId,
    required String body,
  }) async {
    final Comment draft = Comment.draft(
      postId: postId,
      userId: userId,
      body: body,
    );
    final row = await _backend
        .from('post_comments')
        .insert(draft.toInsertMap())
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    return Comment.fromMap(Map<String, dynamic>.from(row as Map));
  }

  /// P43: authenticated reply insert (one level; the trigger rejects a reply
  /// to a reply and a parent on another post).
  Future<Comment> addCommentReplyRow({
    required String postId,
    required String userId,
    required String body,
    required String parentCommentId,
  }) async {
    final Comment draft = Comment.draft(
      postId: postId,
      userId: userId,
      body: body,
      parentCommentId: parentCommentId,
    );
    final row = await _backend
        .from('post_comments')
        .insert(draft.toInsertMap())
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    return Comment.fromMap(Map<String, dynamic>.from(row as Map));
  }

  /// P43: rewrites the body of an own comment and returns the stored row.
  ///
  /// `edited_at` is never sent; the server trigger stamps it.
  Future<Comment> updateCommentRow({
    required String commentId,
    required String body,
  }) async {
    final Object row = await _backend
        .from('post_comments')
        // `edited_at` is server-stamped, so it is deliberately absent here.
        .update(<String, dynamic>{'body': body.trim()})
        .eq('id', commentId)
        .select()
        .single()
        .timeout(const Duration(seconds: 15));
    return Comment.fromMap(Map<String, dynamic>.from(row as Map));
  }

  /// Comment delete (RLS: own rows only).
  Future<void> deleteCommentRow(String commentId) {
    return _backend
        .from('post_comments')
        .delete()
        .eq('id', commentId)
        .timeout(const Duration(seconds: 15));
  }

  // ------------------------------------------------------------------
  // Booking history + cancel (F02 wiring; Edge deploy lands in F07).
  // ------------------------------------------------------------------

  /// History repository for one owner. Row reads are direct REST (RLS
  /// owner-only); cancel goes through the `cancel-booking` Edge Function,
  /// which fails with a genuine error until F07 deploys it.
  BookingHistoryRepository historyFor(String ownerId) {
    return BookingHistoryRepository(
      fetchRows: (String owner) async {
        final rows = await _backend
            .from('bookings')
            .select()
            .eq('user_id', owner)
            .order('created_at', ascending: false)
            .timeout(const Duration(seconds: 15));
        return (rows as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
      },
      cancelRpc: ({required String ownerId, required String bookingId}) async {
        final FunctionResponse response = await _backend.functions
            .invoke(
              'cancel-booking',
              body: <String, String>{'booking_id': bookingId},
            )
            .timeout(const Duration(seconds: 30));
        final Map<String, dynamic> data = Map<String, dynamic>.from(
          response.data as Map,
        );
        return data['status'] == 'CANCELLED';
      },
    );
  }

  // ------------------------------------------------------------------
  // Booking submit (F07): payment-to-booking through the `book-trip` Edge
  // Function. The app never touches booking tables or the service-role key;
  // the Edge verifies the user JWT and calls the service-role-only
  // `book_trip_service` RPC with the VERIFIED uid. Returns the server-issued
  // booking id (uuid) on CONFIRMED; throws [BookingSubmitException] with the
  // genuine server code otherwise. Never fabricates a booking or ticket.
  // ------------------------------------------------------------------

  /// Submits one atomic booking after a simulated-success payment.
  ///
  /// [requestId] MUST be a UUID (Edge-enforced; the pre-F07 legacy
  /// pay-plus-microseconds simulation keys are rejected as INVALID_REQUEST).
  /// Callers pass `PaymentState.requestId`, constructed with a real UUID at
  /// the payment step so retries reuse the same idempotency key.
  Future<String> submitBooking({
    required String tripId,
    required String requestId,
    required List<String> passengerNames,
    required List<String> seatCodes,
    required bool simulateSuccess,
  }) {
    final body = buildBookTripBody(
      tripId: tripId,
      requestId: requestId,
      passengerNames: passengerNames,
      seatCodes: seatCodes,
      simulateSuccess: simulateSuccess,
    );
    return _backend.functions
        .invoke('book-trip', body: body)
        .timeout(const Duration(seconds: 30))
        .then<String>(
          (FunctionResponse response) {
            final data = Map<String, dynamic>.from(response.data as Map);
            return parseBookTripResponse(data);
          },
          onError: (Object error) {
            if (error is FunctionException) {
              // Status 0 means the request never reached the Edge (transport
              // or timeout), so no server reason exists; the caller keeps its
              // "check your connection" copy for that case.
              if (error.status == 0) throw error;
              // `functions.invoke` throws before any body is read when the
              // Edge rejects the JWT, so the Edge's own UNAUTHORIZED payload
              // never arrives. Map status + body here instead of letting the
              // screen report a generic "check your connection" failure.
              throw BookingSubmitException(
                bookingErrorCode(error.status, error.details),
              );
            }
            throw error;
          },
        );
  }

  // ------------------------------------------------------------------
  // BYOK vault (account-scoped in F03; null scope until then).
  // ------------------------------------------------------------------

  /// Vault scoped to one account so two accounts never share key material.
  ByokVault vaultFor(String? accountId) =>
      ByokVault(backend: SecureStorageBackend(), accountId: accountId);
}

/// Maps a failed `functions.invoke` call onto the public booking error code.
///
/// Pure so the status/body contract is testable without a live client. The
/// Edge sends a JSON `{code}` body with every non-2xx; that code names the
/// genuine cause (`TRIP_UNAVAILABLE`, `SEAT_UNAVAILABLE`, ...). Only when no
/// code is readable does the HTTP status decide, and the last resort is the
/// generic `BOOKING_FAILED` (never a bare status number on screen).
String bookingErrorCode(int status, Object? details) {
  if (status == 401 || status == 403) return 'UNAUTHORIZED';
  final String? code = _serverErrorCode(details);
  if (code != null) return code;
  if (status == 429) return 'RATE_LIMITED';
  return 'BOOKING_FAILED';
}

/// Reads the `code` field from an Edge Function error payload. `invoke`
/// surfaces the decoded JSON body as [FunctionException.details]; anything
/// that is not a map with a non-empty string code returns null.
String? _serverErrorCode(Object? details) {
  if (details is Map) {
    final Object? code = details['code'];
    if (code is String && code.isNotEmpty) return code;
  }
  return null;
}

/// Genuine booking-submit failure from the `book-trip` Edge Function.
///
/// [code] is the server's public code (`SEAT_UNAVAILABLE`,
/// `TRIP_UNAVAILABLE`, `IDEMPOTENCY_CONFLICT`, `INVALID_REQUEST`,
/// `UNAUTHORIZED`, `BOOKING_FAILED`, ...). Screens map codes to honest
/// user-facing messages; `SEAT_UNAVAILABLE` must also trigger a seat
/// revalidation so the user reselects from live inventory.
class BookingSubmitException implements Exception {
  final String code;

  const BookingSubmitException(this.code);

  /// Human-readable message naming the genuine failure (no fake booking).
  String get message {
    switch (code) {
      case 'SEAT_UNAVAILABLE':
        return 'Those seats were just taken. No booking was created — '
            'please go back and pick from the live seat map.';
      case 'TRIP_UNAVAILABLE':
        return 'This trip is no longer available for booking. '
            'No booking was created.';
      case 'IDEMPOTENCY_CONFLICT':
        return 'This payment was already used for a different booking. '
            'No duplicate booking was created.';
      case 'PAYMENT_SIMULATION_FAILED':
        return 'DEMONSTRATION ONLY — payment simulation failed, '
            'no booking created, no charge.';
      case 'UNAUTHORIZED':
        return 'Please sign in again to complete the booking.';
      case 'RATE_LIMITED':
        return 'Too many booking attempts in a row. '
            'Please wait a moment and try again.';
      case 'ALREADY_CANCELLED':
        return 'This booking was already cancelled, so it cannot be reused. '
            'No new booking was created.';
      case 'INVALID_REQUEST':
        return 'The server rejected this booking request. '
            'No booking was created.';
      default:
        // Consumer gate: unknown server codes never reach the UI as
        // `Booking failed (SOME_CODE)`. The code stays on the exception
        // ([toString]) for logs.
        return 'The booking could not be completed. '
            'No booking was created.';
    }
  }

  @override
  String toString() => 'BookingSubmitException($code)';
}

/// Pure payload builder for the `book-trip` Edge Function body.
///
/// Mirrors the Edge's contract (`trip_id`, `request_id` UUIDs; 1–4
/// passengers; `seat_codes` aligned 1:1 with passengers;
/// `simulateSuccess` boolean). The Edge is the enforcer — this builder
/// only shapes the map so it is hermetically unit-testable.
Map<String, Object?> buildBookTripBody({
  required String tripId,
  required String requestId,
  required List<String> passengerNames,
  required List<String> seatCodes,
  required bool simulateSuccess,
}) {
  return <String, Object?>{
    'trip_id': tripId,
    'request_id': requestId,
    'passengers': <Map<String, String>>[
      for (final name in passengerNames) {'name': name.trim()},
    ],
    'seat_codes': List<String>.of(seatCodes),
    'simulateSuccess': simulateSuccess,
  };
}

/// Pure response parser for the `book-trip` Edge Function.
///
/// Returns the server-issued booking id on a CONFIRMED status payload;
/// throws [BookingSubmitException] with the genuine server code otherwise.
/// Never synthesises an id.
String parseBookTripResponse(Map<String, dynamic> data) {
  final status = data['status'];
  final bookingId = data['booking_id'];
  if (status == 'CONFIRMED' && bookingId is String && bookingId.isNotEmpty) {
    return bookingId;
  }
  final code = data['code'];
  if (code is String && code.isNotEmpty) {
    throw BookingSubmitException(code);
  }
  if (status == 'PAYMENT_SIMULATION_FAILED') {
    throw const BookingSubmitException('PAYMENT_SIMULATION_FAILED');
  }
  throw const BookingSubmitException('BOOKING_FAILED');
}

/// Display reference derived from a server-issued booking uuid.
///
/// Strips dashes and takes the first 8 hex chars uppercased (e.g.
/// `A1B2C3D4`) — a deterministic display transform of the real id, valid
/// per `TicketData.isValidReference` (bookings have no short human
/// reference column; the full uuid remains the cancel/history key).
/// Throws [ArgumentError] when no 8 hex chars can be derived.
String displayReferenceForBookingId(String bookingId) {
  final hex = bookingId.replaceAll('-', '');
  if (hex.length < 8 ||
      !RegExp(r'^[0-9a-fA-F]{8}').hasMatch(hex.substring(0, 8))) {
    throw ArgumentError.value(
      bookingId,
      'bookingId',
      'Cannot derive a display reference',
    );
  }
  return hex.substring(0, 8).toUpperCase();
}

/// Validated bootstrap config parts for composing URL-bound clients.
///
/// Reads the config that reached `ready` during startup; never key
/// material beyond the publishable key already held by the app.
class AppConfigParts {
  final String url;
  final String anonKey;

  const AppConfigParts({required this.url, required this.anonKey});

  factory AppConfigParts.current() {
    final config = SupabaseBootstrap.instance.config;
    if (config == null) {
      throw StateError(
        'SupabaseBootstrap has no ready config; '
        'AppDependencies.create() requires a successful initialize.',
      );
    }
    return AppConfigParts(
      url: config.supabaseUrl,
      anonKey: config.supabaseAnonKey,
    );
  }
}
