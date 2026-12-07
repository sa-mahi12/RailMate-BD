import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../design/design.dart';
import '../features/board/comments/comment.dart';
import '../features/board/comments/comment_subscription.dart';
import '../features/board/media/attachment_view.dart';
import '../features/board/moderation/report_dialog.dart';
import '../features/board/post/post.dart';
import '../features/board/post/post_delete.dart';
import '../features/board/post/hidden_posts_screen.dart';
import '../features/board/post/post_feed_realtime.dart';
import '../features/board/post/post_feed_state.dart';
import '../features/board/post/feed_screen.dart';
import '../features/moderation/moderation.dart';
import '../features/admin/staff_admin_screen.dart';
import '../features/admin/staff_admin_service.dart';
import 'board_edit_host.dart';
import '../features/board/post/post_screen.dart';
import '../features/board/profile/public_profile_screen.dart';
import '../features/board/ratings/rating_realtime.dart';
import '../features/board/reactions/reaction_realtime.dart';
import '../features/board/share/post_actions.dart';
import '../features/booking/passenger_ui/passenger.dart';
import '../features/booking/passenger_ui/passenger_form_state.dart';
import '../features/booking/payment_ui/payment_state.dart';
import '../features/booking/seat_ui/seat_selection_state.dart';
import '../features/bookings/booking_history.dart';
import '../features/bookings/booking_history_screen.dart';
import '../features/profile/profile_screen.dart';
import '../features/project/erd_screen.dart';
import '../features/project/requirements_screen.dart';
import '../features/search/home/recent_searches_store.dart';
import '../features/search/home/upcoming_booking.dart';
import '../features/search/home_search_screen.dart';
import '../features/search/models/station.dart';
import '../features/search/models/trip.dart';
import '../features/timetable/official_timetable_screen.dart';
import '../features/timetable/timetable_repository.dart';
import '../features/search/search_date_utils.dart';
import '../features/search/search_state.dart';
import '../features/ticket/ticket_data.dart';
import 'dependencies.dart';
import 'routes.dart';

/// Four-tab bottom-navigation shell (F02 wired, F16 aligns tabs).
///
/// Tabs: Home/Search, Bookings, Board, Profile (navigation contract). Each
/// tab keeps its own [Navigator] (via [_TabNavigator] + per-tab [GlobalKey])
/// inside an [IndexedStack], so inner routes stack per tab and the system
/// back button pops inner routes first; a back press on a tab root stays in
/// the app (handled in [_onBack]) instead of exiting.
///
/// Every backend call in this shell flows through [dependencies], built once
/// in `main.dart` after real `Supabase.initialize`. Failures surface through
/// each screen's normal error path — no fake rows anywhere.
///
/// Station Guide is reachable from the guide card/button on the Home tab
/// ([HomeSearchScreen.onStationGuideTap]) plus its named routes — it is not
/// a bottom tab (F16).
class HomeShell extends StatefulWidget {
  final AppDependencies dependencies;

  /// Test seam: inject a feed whose reads can be counted. Production leaves
  /// this null and the shell builds its own [PostFeedState].
  final PostFeedState? boardFeed;

  /// Test seam: clock for the feed freshness window. Production leaves this
  /// null and the shell uses [DateTime.now].
  final DateTime Function()? clock;

  const HomeShell({
    super.key,
    required this.dependencies,
    this.boardFeed,
    this.clock,
  });

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _index = 0;

  /// Guards the one-shot booking submit: a second `onSucceeded` (for example
  /// from a duplicated payment event) can never issue a second booking call.
  bool _bookingSubmitInFlight = false;

  final List<GlobalKey<NavigatorState>> _keys =
      List<GlobalKey<NavigatorState>>.generate(
        4,
        (_) => GlobalKey<NavigatorState>(),
      );

  /// P43: the official timetable reads only the bundled dataset; it never
  /// touches the demo booking repository or Supabase.
  late final TimetableRepository _officialTimetable = TimetableRepository();

  late final SearchState _searchState = SearchState(
    api: widget.dependencies.searchApi,
    graphqlClient: widget.dependencies.graphql,
  );
  late final PostFeedState _boardFeed =
      widget.boardFeed ??
      PostFeedState(
        fetchPosts: widget.dependencies.fetchBoardPosts,
        fetchPage: widget.dependencies.fetchBoardPostPage,
      );

  /// When the feed last completed a read. Realtime only sees events that
  /// happen while its socket is connected, so posts created while the app was
  /// backgrounded are never replayed; this timestamp drives the freshness
  /// reload on resume and on returning to the Board tab.
  DateTime? _boardLoadedAt;

  /// Single-flight guard for [_refreshBoardIfStale] (a resume, a tab switch
  /// and the post-insert enrichment reload must never stack).
  bool _boardReloadInFlight = false;

  /// Fired on app resume so expanded comment threads re-read rows that
  /// realtime could not replay while the socket was down.
  final ValueNotifier<int> _boardResumeTick = ValueNotifier<int>(0);

  /// F13 live-update subscription for the board feed (transport-free seam:
  /// the shell maps the channel into [BoardPostEvent]s).
  final BoardPostFeedRealtime _boardRealtime = BoardPostFeedRealtime();
  StreamController<BoardPostEvent>? _boardEvents;
  RealtimeChannel? _boardChannel;

  /// Teacher final gate: one shared channel each for `post_comments`,
  /// `post_reactions` and `post_ratings`, mapped into typed events and fanned
  /// out to the cards that own the affected post. One channel per table (not
  /// per card) keeps the subscription count constant and two-client behaviour
  /// deterministic.
  StreamController<CommentRealtimeEvent>? _commentEvents;
  RealtimeChannel? _commentChannel;
  StreamController<ReactionRealtimeEvent>? _reactionEvents;
  RealtimeChannel? _reactionChannel;
  StreamController<RatingRealtimeEvent>? _ratingEvents;
  RealtimeChannel? _ratingChannel;

  /// P42: `post_attachments` channel. The `posts` channel carries no
  /// attachment columns, so an attachment insert from another client triggers
  /// one bounded feed reload instead of inventing rows locally.
  RealtimeChannel? _attachmentChannel;
  bool _attachmentRefreshInFlight = false;

  /// P44: a realtime `posts` INSERT carries only the row, not the joined
  /// author card. One bounded reload enriches it instead of rendering a card
  /// with no author.
  bool _postEnrichRefreshInFlight = false;

  /// P44: private per-account hide-sync channel.
  ///
  /// Table replication was rejected: Realtime cannot RLS-filter DELETE
  /// payloads, so another account could see an unhide. A private Broadcast
  /// topic (`hide-sync:<uid>`) is authorised by RLS on `realtime.messages`, so
  /// only this account can read or write it. Events are hints only: the
  /// database stays the source of truth and a reload still runs under RLS.
  RealtimeChannel? _hideChannel;
  String? _hideTopicUid;

  @override
  void initState() {
    super.initState();
    widget.dependencies.auth.addListener(_onAuthChanged);
    WidgetsBinding.instance.addObserver(this);
    // The board feed owns no loading trigger of its own: without this, the
    // tab would sit in `idle` forever rendering a blank list (proven on the
    // emulator — no skeleton, no empty state, just white). One lightweight
    // window query at shell startup; the tab then shows loading → rows or
    // the honest empty state.
    unawaited(
      _boardFeed.load().whenComplete(
        () => _boardLoadedAt = (widget.clock ?? DateTime.now)(),
      ),
    );
    _subscribeBoardRealtime();
    _subscribeCommentRealtime();
    _subscribeReactionRealtime();
    _subscribeRatingRealtime();
    _subscribeAttachmentRealtime();
    _syncHideChannel();
    // P43: retry Storage deletes that a previous session could not confirm.
    // Best-effort and silent: the My-posts screen still shows a pending banner
    // if a row remains, so nothing is claimed as deleted.
    if (widget.dependencies.client != null) {
      unawaited(
        retryOwnMediaCleanup(widget.dependencies)
            .catchError((_) => const MediaCleanupRetryResult()),
      );
    }
  }

  /// Subscribes to `postgres_changes` on `public.posts` so inserts, updates
  /// and deletes from other clients merge into [_boardFeed] without
  /// pull-to-refresh. Null client (widget tests, unwired hosts) means an
  /// honest non-live list: no channel is opened and no rows are fabricated.
  void _subscribeBoardRealtime() {
    final SupabaseClient? client = widget.dependencies.client;
    if (client == null) return;
    final StreamController<BoardPostEvent> events =
        StreamController<BoardPostEvent>.broadcast();
    _boardEvents = events;
    final RealtimeChannel channel = client.channel('public:board-posts');
    _boardChannel = channel;
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'posts',
          callback: (PostgresChangePayload payload) {
            if (_boardChannel == null) return;
            final BoardPostEvent? event = _mapBoardPayload(payload);
            if (event != null) events.add(event);
          },
        )
        .subscribe();
    unawaited(
      _boardRealtime.subscribe(
        stream: events.stream,
        onEvent: (BoardPostEvent event) {
          if (!mounted) return;
          applyPostEventToFeed(_boardFeed, event);
          if (event.kind == BoardPostEventKind.insert &&
              event.post?.author == null &&
              !_postEnrichRefreshInFlight) {
            _postEnrichRefreshInFlight = true;
            unawaited(
              _boardFeed.refresh().whenComplete(() {
                _postEnrichRefreshInFlight = false;
              }),
            );
          }
        },
      ),
    );
  }

  /// Re-reads the newest board page when the last read is older than
  /// [maxAge]. Realtime has no backfill: a post created while the app was
  /// backgrounded, or while the socket was down, produces no event at all, so
  /// the feed stayed stale until the reader pulled to refresh (reported on
  /// 2026-12-07 during two-account testing). This runs on app resume and on
  /// every return to the Board tab; it is single-flight and never runs while
  /// the feed is already loading.
  Future<void> _refreshBoardIfStale({
    Duration maxAge = const Duration(seconds: 10),
  }) async {
    if (!mounted || _boardReloadInFlight || _boardFeed.isLoading) return;
    final DateTime? loadedAt = _boardLoadedAt;
    final DateTime now = (widget.clock ?? DateTime.now)();
    if (loadedAt != null && now.difference(loadedAt) < maxAge) {
      return;
    }
    _boardReloadInFlight = true;
    try {
      await _boardFeed.refresh();
    } finally {
      _boardReloadInFlight = false;
      _boardLoadedAt = (widget.clock ?? DateTime.now)();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _boardResumeTick.value++;
      unawaited(_refreshBoardIfStale());
    }
  }

  /// Maps one realtime payload onto a [BoardPostEvent]; returns null when
  /// the payload carries no usable row (malformed payloads are dropped,
  /// never synthesised into posts).
  BoardPostEvent? _mapBoardPayload(PostgresChangePayload payload) {
    final String eventId = payload.commitTimestamp.toIso8601String();
    switch (payload.eventType) {
      case PostgresChangeEvent.insert:
      case PostgresChangeEvent.update:
        if (payload.newRecord.isEmpty) return null;
        try {
          final Post post = Post.fromMap(
            Map<String, dynamic>.from(payload.newRecord),
          );
          return BoardPostEvent(
            eventId: eventId,
            kind: payload.eventType == PostgresChangeEvent.insert
                ? BoardPostEventKind.insert
                : BoardPostEventKind.update,
            post: post,
          );
        } catch (_) {
          return null;
        }
      case PostgresChangeEvent.delete:
        final Object? id = payload.oldRecord['id'];
        if (id == null) return null;
        return BoardPostEvent(
          eventId: eventId,
          kind: BoardPostEventKind.delete,
          postId: id.toString(),
        );
      default:
        return null;
    }
  }

  void _onAuthChanged() {
    _syncHideChannel();
    if (mounted) setState(() {});
  }

  /// P42: reload the feed when an attachment row changes on another client.
  /// Bounded (one in-flight refresh at a time) and never synthesises a row.
  void _subscribeAttachmentRealtime() {
    final SupabaseClient? client = widget.dependencies.client;
    if (client == null) return;
    final RealtimeChannel channel = client.channel('public:board-attachments');
    _attachmentChannel = channel;
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'post_attachments',
          callback: (PostgresChangePayload payload) {
            if (_attachmentChannel == null || _attachmentRefreshInFlight) {
              return;
            }
            _attachmentRefreshInFlight = true;
            unawaited(
              _boardFeed.refresh().whenComplete(() {
                _attachmentRefreshInFlight = false;
              }),
            );
          },
        )
        .subscribe();
  }

  /// P44: attaches the private hide-sync topic for the signed-in account.
  /// Called at startup and on every auth change, because the topic name
  /// contains the account id.
  ///
  /// Table replication was rejected: Realtime cannot RLS-filter DELETE
  /// payloads, so a live probe showed another account receiving an unhide.
  /// A private Broadcast topic is authorised by RLS on `realtime.messages`,
  /// so only this account can read or write it. Events are hints only: the
  /// database stays the source of truth and a reload still runs under RLS.
  void _syncHideChannel() {
    final SupabaseClient? client = widget.dependencies.client;
    final String? uid = _uid;
    if (client == null || uid == null) {
      final RealtimeChannel? stale = _hideChannel;
      _hideChannel = null;
      _hideTopicUid = null;
      if (stale != null && client != null) {
        unawaited(client.removeChannel(stale));
      }
      return;
    }
    if (_hideTopicUid == uid && _hideChannel != null) return;
    final RealtimeChannel? previous = _hideChannel;
    _hideChannel = null;
    if (previous != null) unawaited(client.removeChannel(previous));
    final RealtimeChannel channel = client.channel(
      'hide-sync:$uid',
      opts: const RealtimeChannelConfig(private: true),
    );
    _hideChannel = channel;
    _hideTopicUid = uid;
    channel
        .onBroadcast(
          event: 'hide',
          callback: (Map<String, dynamic> payload) {
            if (_hideChannel != channel) return;
            final Object? raw = payload['post_id'];
            if (raw is String && raw.isNotEmpty) _boardFeed.removePost(raw);
          },
        )
        .onBroadcast(
          event: 'unhide',
          callback: (Map<String, dynamic> payload) {
            if (_hideChannel != channel) return;
            // Never guess where a restored row belongs: reload from the server.
            unawaited(_boardFeed.refresh());
          },
        )
        .subscribe();
  }

  /// Tells this account's other devices that the hide list changed.
  void _sendHideSignal(String event, String postId) {
    final RealtimeChannel? channel = _hideChannel;
    if (channel == null) return;
    unawaited(() async {
      try {
        await channel.sendBroadcastMessage(
          event: event,
          payload: <String, dynamic>{'post_id': postId},
        );
      } catch (_) {
        // A missed hint only means the other device refreshes later.
      }
    }());
  }

  /// P42: native share sheet with the canonical permanent link.
  void _sharePost(Post post) {
    final String? id = post.id;
    if (id == null || id.isEmpty) return;
    unawaited(shareBoardPost(body: post.body, postId: id));
  }

  /// P42: copy the canonical permanent link.
  Future<void> _copyPostLink(Post post) async {
    final String? id = post.id;
    if (id == null || id.isEmpty) return;
    final bool ok = await copyBoardPostLink(id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'Link copied' : "Couldn't copy the link.")),
    );
  }

  /// P43: report a post into the unified moderation queue.
  ///
  /// When the moderation service is wired the sheet submits through
  /// `submit_report` (server-validated target + reason) and the client never
  /// writes the queue itself. Without it the P42 reporter table is still used,
  /// so an older host keeps working.
  Future<void> _reportPost(Post post) async {
    final String? id = post.id;
    final String? uid = _uid;
    if (id == null || id.isEmpty) return;
    if (uid == null) {
      _notice('Sign in to report a post.');
      return;
    }
    final ModerationService? moderation = widget.dependencies.moderation;
    final ReportDraft? draft = await showBoardReportDialog(
      context,
      target: ReportTarget.post,
      targetLabel: post.body.length > 120
          ? '${post.body.substring(0, 120)}…'
          : post.body,
      targetId: id,
      submitter: moderation?.submitReport,
    );
    if (draft == null) return;
    if (moderation != null) {
      _notice('Report sent. Thank you.');
      return;
    }
    try {
      await widget.dependencies.reportBoardPost(
        postId: id,
        reporterId: uid,
        reason: draft.reason.dbValue,
        details: draft.details,
      );
      if (!mounted) return;
      _notice('Report sent. Thank you.');
    } catch (_) {
      if (!mounted) return;
      _notice("Couldn't send the report. Try again later.");
    }
  }

  /// P43: report one comment into the unified moderation queue.
  ///
  /// The reply/thread author is the target author; the comment id is the
  /// target. A report never hides the comment by itself.
  Future<void> _reportComment(String commentId) async {
    final String? uid = _uid;
    if (uid == null) {
      _notice('Sign in to report a comment.');
      return;
    }
    final ModerationService? moderation = widget.dependencies.moderation;
    final ReportDraft? draft = await showBoardReportDialog(
      context,
      target: ReportTarget.comment,
      targetLabel: 'this comment',
      targetId: commentId,
      submitter: moderation?.submitReport,
    );
    if (draft == null) return;
    if (moderation != null) {
      _notice('Report sent. Thank you.');
      return;
    }
    _notice('Reporting needs the moderation service. Try again later.');
  }

  /// P43: report a public profile into the unified moderation queue.
  Future<void> _reportProfile(String userId, String label) async {
    final String? uid = _uid;
    if (uid == null) {
      _notice('Sign in to report a profile.');
      return;
    }
    if (uid == userId) return;
    final ModerationService? moderation = widget.dependencies.moderation;
    final ReportDraft? draft = await showBoardReportDialog(
      context,
      target: ReportTarget.user,
      targetLabel: label,
      targetId: userId,
      submitter: moderation?.submitReport,
    );
    if (draft == null) return;
    if (moderation != null) {
      _notice('Report sent. Thank you.');
      return;
    }
    try {
      await widget.dependencies.reportBoardUser(
        reportedUserId: userId,
        reporterId: uid,
        reason: draft.reason.dbValue,
        details: draft.details,
      );
      if (!mounted) return;
      _notice('Report sent. Thank you.');
    } catch (_) {
      if (!mounted) return;
      _notice("Couldn't send the report. Try again later.");
    }
  }

  void _notice(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// Opens the teacher-facing course checklist on the tab that asked for it.
  void _openCourseGuide() {
    final NavigatorState? nav = _keys[_index].currentState;
    if (nav == null) return;
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => RequirementsScreen(onOpenDemo: _openRequirementDemo),
      ),
    );
  }

  /// "Show me" from the checklist.
  ///
  /// Screens are pushed on top of the checklist, so the system back button
  /// returns to the list the teacher was reading. Tab switches cannot keep it,
  /// so the checklist is closed and a one-tap route back is left behind.
  void _openRequirementDemo(String key) {
    final NavigatorState? nav = _keys[_index].currentState;
    if (nav == null) return;

    switch (key) {
      case 'guide':
        nav.pushNamed(AppRoutes.guide);
        return;
      case 'ai':
        nav.pushNamed(AppRoutes.keySetup);
        return;
      case 'signup':
        nav.pushNamed(AppRoutes.register);
        return;
      case 'erd':
        nav.push(MaterialPageRoute<void>(builder: (_) => const ErdScreen()));
        return;
    }

    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(nav.context);
    if (nav.canPop()) nav.pop();
    switch (key) {
      case 'search':
        setState(() => _index = 0);
      case 'board':
        setState(() => _index = 2);
      case 'bookings':
        setState(() => _index = 1);
      case 'profile':
        setState(() => _index = 3);
      default:
        return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Feature open. The checklist is one tap away.'),
          action: SnackBarAction(
            label: 'Checklist',
            onPressed: _openCourseGuide,
          ),
        ),
      );
  }

  /// P43: author edit from a card menu. Opens the composer prefilled; the
  /// database still enforces ownership, so this is navigation only.
  Future<void> _editPost(Post post) async {
    final String? uid = _uid;
    final BuildContext? host = _keys[2].currentContext;
    if (uid == null || host == null || post.userId != uid) return;
    await openBoardEditor(
      host,
      post: post,
      userId: uid,
      dependencies: widget.dependencies,
    );
    if (!mounted) return;
    // Another client may have edited too; reconcile from the server.
    await _boardFeed.refresh();
  }

  /// P43: author delete from a card menu, with the same retryable media
  /// cleanup as My posts. Returns true only when the row is gone.
  Future<bool> _deletePost(Post post) async {
    final String? uid = _uid;
    final String? postId = post.id;
    if (uid == null || postId == null || postId.isEmpty) return false;
    if (post.userId != uid) return false;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialog) => AlertDialog(
        title: const Text('Delete post?'),
        content: const Text(
          'This removes the post and its attachments. Media cleanup is '
          'retried automatically if it cannot finish now.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    final PostDeleteOutcome outcome = await deleteOwnBoardPost(
      post: post,
      ownerId: uid,
      dependencies: widget.dependencies,
    );
    if (!mounted) return false;
    if (!outcome.deleted) {
      _notice(
        outcome.errorMessage ?? "Couldn't delete the post. Please try again.",
      );
      return false;
    }
    _boardFeed.removePost(postId);
    _notice(
      outcome.mediaCleanupPending
          ? 'Post deleted. Media cleanup pending.'
          : 'Post deleted.',
    );
    return true;
  }

  /// P43: hide one post for this reader only. The server enforces the
  /// per-reader filter, so the card can leave the feed immediately; the
  /// author is never told. Returns true when the hide was stored.
  Future<bool> _hidePost(Post post) async {
    final String? id = post.id;
    if (id == null || id.isEmpty) return false;
    if (_uid == null) {
      _notice('Sign in to hide a post.');
      return false;
    }
    try {
      await widget.dependencies.hideBoardPost(id);
    } catch (_) {
      if (!mounted) return false;
      _notice("Couldn't hide that post. Try again.");
      return false;
    }
    if (!mounted) return false;
    _boardFeed.removePost(id);
    _sendHideSignal('hide', id);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Post hidden from your board.'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => unawaited(_unhidePost(id)),
        ),
      ),
    );
    return true;
  }

  /// Undo for [_hidePost]: drops the hide row, then reloads so the post comes
  /// back where the server puts it.
  Future<void> _unhidePost(String postId) async {
    try {
      await widget.dependencies.unhideBoardPost(postId);
    } catch (_) {
      if (!mounted) return;
      _notice(
        "Couldn't unhide that post. Open Profile → Hidden posts to retry.",
      );
      return;
    }
    if (!mounted) return;
    _sendHideSignal('unhide', postId);
    await _boardFeed.refresh();
  }

  /// P43: block the author of one post. Confirmed first; blocking is
  /// symmetric server-side, so their posts disappear for both accounts.
  Future<bool> _blockAuthor(Post post) async {
    final ModerationService? moderation = widget.dependencies.moderation;
    final String? uid = _uid;
    final String authorId = post.userId;
    if (moderation == null || uid == null) return false;
    if (authorId.isEmpty || authorId == uid) return false;
    final String label = post.author?.label ?? 'this traveller';
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialog) => AlertDialog(
        title: Text('Block $label?'),
        content: const Text(
          'You will not see their posts and they will not see yours. You can '
          'unblock them from Profile → Blocked accounts.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('Block'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    try {
      await moderation.blockUser(authorId);
    } catch (_) {
      if (!mounted) return false;
      _notice("Couldn't block this account. Try again.");
      return false;
    }
    if (!mounted) return false;
    _notice('$label blocked.');
    await _boardFeed.refresh();
    return true;
  }

  /// P43: opens the staff console. Every capability is re-checked on the
  /// server; this stack is only navigation, so a non-staff account lands on
  /// the neutral "Not available" gate and sees no queue.
  void _openModeration(BuildContext host, ModerationService moderation) {
    void openCase(BuildContext from, String caseId) {
      Navigator.of(from).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              ModerationCaseScreen(service: moderation, caseId: caseId),
        ),
      );
    }

    Navigator.of(host).push(
      MaterialPageRoute<void>(
        builder: (BuildContext consoleContext) => ModerationOverviewScreen(
          service: moderation,
          onOpenQueue: () => Navigator.of(consoleContext).push(
            MaterialPageRoute<void>(
              builder: (_) => ModerationQueueScreen(
                service: moderation,
                onOpenCase: (String id) => openCase(consoleContext, id),
              ),
            ),
          ),
          onOpenAudit: () => Navigator.of(consoleContext).push(
            MaterialPageRoute<void>(
              builder: (_) => ModerationAuditScreen(service: moderation),
            ),
          ),
          onOpenCase: (String id) => openCase(consoleContext, id),
        ),
      ),
    );
  }

  /// P44: opens staff role administration. The screen itself is behind
  /// [StaffGate] and `roles_manage`, and the database re-checks every call.
  void _openStaffAdmin(BuildContext host, StaffAdminService staffAdmin) {
    final ModerationService? moderation = widget.dependencies.moderation;
    if (moderation == null) return;
    Navigator.of(host).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            StaffAdminScreen(identityService: moderation, service: staffAdmin),
      ),
    );
  }

  /// P42: opens the author's public profile inside the Board tab.
  void _openProfile(Post post) {
    final String authorId = post.userId;
    if (authorId.isEmpty) return;
    final ModerationService? moderation = widget.dependencies.moderation;
    _keys[2].currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => PublicProfileScreen(
          userId: authorId,
          fetchProfile: widget.dependencies.fetchPublicProfile,
          fetchPosts: (String id) =>
              widget.dependencies.fetchBoardPostsByAuthor(id),
          resolveAttachmentUrl: widget.dependencies.boardAttachmentUrl,
          openExternal: openExternalHttps,
          onReportProfile: () =>
              _reportProfile(authorId, post.author?.label ?? 'This traveller'),
          onOpenPost: (Post tapped) => _openPost(tapped.id ?? ''),
          safetyBar: moderation == null || _uid == null || _uid == authorId
              ? null
              : ProfileSafetyBar(
                  service: moderation,
                  targetUserId: authorId,
                  currentUserId: _uid!,
                  targetLabel: post.author?.label ?? 'this traveller',
                ),
        ),
      ),
    );
  }

  /// P42: opens one post (permanent link target) inside the Board tab.
  void _openPost(String postId) {
    if (postId.isEmpty) return;
    _keys[2].currentState?.push(
      MaterialPageRoute<void>(builder: (_) => _postScreen(postId)),
    );
  }

  /// One permalink screen with every card seam wired, so the feed, a public
  /// profile and a re-opened post all behave identically.
  BoardPostScreen _postScreen(String postId) {
    final String? uid = _uid;
    return BoardPostScreen(
      postId: postId,
      fetchPost: widget.dependencies.fetchBoardPostById,
      imageUrlFor: widget.dependencies.boardImageUrl,
      resolveAttachmentUrl: widget.dependencies.boardAttachmentUrl,
      openExternal: openExternalHttps,
      currentUserId: uid,
      fetchReactions: widget.dependencies.fetchBoardReactions,
      upsertReaction: widget.dependencies.upsertBoardReaction,
      deleteReaction: widget.dependencies.deleteBoardReaction,
      fetchRatings: widget.dependencies.fetchBoardRatings,
      upsertRating: widget.dependencies.upsertBoardRating,
      deleteRating: widget.dependencies.deleteBoardRating,
      fetchComments: widget.dependencies.fetchComments,
      addComment: widget.dependencies.addCommentRow,
      deleteComment: widget.dependencies.deleteCommentRow,
      addReply: widget.dependencies.addCommentReplyRow,
      updateComment: widget.dependencies.updateCommentRow,
      onReportComment: _reportComment,
      commentEvents: _commentEvents?.stream,
      reactionEvents: _reactionEvents?.stream,
      ratingEvents: _ratingEvents?.stream,
      onShare: _sharePost,
      onCopyLink: _copyPostLink,
      onReportPost: _reportPost,
      onEditPost: (Post post) async {
        await _editPost(post);
        if (!mounted) return;
        // The composer popped itself; replace this permalink with a fresh
        // fetch so the edited body is what the reader sees.
        _keys[2].currentState?.pushReplacement(
          MaterialPageRoute<void>(builder: (_) => _postScreen(postId)),
        );
      },
      onDeletePost: (Post post) async {
        if (!await _deletePost(post)) return;
        if (!mounted) return;
        final NavigatorState? nav = _keys[2].currentState;
        if (nav != null && nav.canPop()) nav.pop();
      },
      onHidePost: (Post post) async {
        if (!await _hidePost(post)) return;
        if (!mounted) return;
        final NavigatorState? nav = _keys[2].currentState;
        if (nav != null && nav.canPop()) nav.pop();
      },
      onBlockAuthor: (Post post) async {
        if (!await _blockAuthor(post)) return;
        if (!mounted) return;
        final NavigatorState? nav = _keys[2].currentState;
        if (nav != null && nav.canPop()) nav.pop();
      },
      onOpenProfile: _openProfile,
    );
  }

  /// Subscribes to `postgres_changes` on `public.post_comments` and fans the
  /// mapped events out to every card. Null client (widget tests, unwired
  /// hosts) means no channel and no synthetic rows.
  void _subscribeCommentRealtime() {
    final SupabaseClient? client = widget.dependencies.client;
    if (client == null) return;
    final StreamController<CommentRealtimeEvent> events =
        StreamController<CommentRealtimeEvent>.broadcast();
    _commentEvents = events;
    final RealtimeChannel channel = client.channel('public:board-comments');
    _commentChannel = channel;
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'post_comments',
          callback: (PostgresChangePayload payload) {
            if (_commentChannel == null) return;
            final CommentRealtimeEvent? event = _mapCommentPayload(payload);
            if (event != null) events.add(event);
          },
        )
        .subscribe();
  }

  /// Subscribes to `postgres_changes` on `public.post_reactions`; cards
  /// reconcile their authoritative counts when their own post changes.
  void _subscribeReactionRealtime() {
    final SupabaseClient? client = widget.dependencies.client;
    if (client == null) return;
    final StreamController<ReactionRealtimeEvent> events =
        StreamController<ReactionRealtimeEvent>.broadcast();
    _reactionEvents = events;
    final RealtimeChannel channel = client.channel('public:board-reactions');
    _reactionChannel = channel;
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'post_reactions',
          callback: (PostgresChangePayload payload) {
            if (_reactionChannel == null) return;
            final ReactionRealtimeEvent? event = _mapReactionPayload(payload);
            if (event != null) events.add(event);
          },
        )
        .subscribe();
  }

  /// Maps one `post_comments` payload onto a typed event. Inserts carry the
  /// full row; deletes carry only the primary key (`id`) because the table
  /// keeps the default replica identity — the owning thread matches it
  /// against the ids it already shows.
  CommentRealtimeEvent? _mapCommentPayload(PostgresChangePayload payload) {
    final String eventId = payload.commitTimestamp.toIso8601String();
    switch (payload.eventType) {
      case PostgresChangeEvent.insert:
      case PostgresChangeEvent.update:
        if (payload.newRecord.isEmpty) return null;
        try {
          final Comment row = Comment.fromMap(
            Map<String, dynamic>.from(payload.newRecord),
          );
          if (row.id == null || row.id!.isEmpty || row.postId.isEmpty) {
            return null;
          }
          return CommentRealtimeEvent(
            eventId: '$eventId:${row.id}',
            kind: CommentEventKind.insert,
            comment: row,
          );
        } catch (_) {
          return null;
        }
      case PostgresChangeEvent.delete:
        final Object? id = payload.oldRecord['id'];
        if (id == null) return null;
        return CommentRealtimeEvent(
          eventId: '$eventId:$id',
          kind: CommentEventKind.delete,
          commentId: id.toString(),
        );
      default:
        return null;
    }
  }

  /// Maps one `post_reactions` payload onto a typed event. The primary key is
  /// (`post_id`, `user_id`), so both insert/update rows and delete old rows
  /// always carry the affected post.
  ReactionRealtimeEvent? _mapReactionPayload(PostgresChangePayload payload) {
    final String eventId = payload.commitTimestamp.toIso8601String();
    final Object? postId =
        payload.newRecord['post_id'] ?? payload.oldRecord['post_id'];
    if (postId == null || postId.toString().isEmpty) return null;
    final Object? userId =
        payload.newRecord['user_id'] ?? payload.oldRecord['user_id'] ?? '';
    final ReactionRealtimeKind? kind = switch (payload.eventType) {
      PostgresChangeEvent.insert => ReactionRealtimeKind.insert,
      PostgresChangeEvent.update => ReactionRealtimeKind.update,
      PostgresChangeEvent.delete => ReactionRealtimeKind.delete,
      _ => null,
    };
    if (kind == null) return null;
    return ReactionRealtimeEvent(
      eventId: '$eventId:$postId:$userId',
      kind: kind,
      postId: postId.toString(),
    );
  }

  /// Subscribes to `postgres_changes` on `public.post_ratings` (1-5 star
  /// ratings, R-07). Same shared-channel shape as comments/reactions; cards
  /// reconcile their authoritative average/count when their own post changes.
  void _subscribeRatingRealtime() {
    final SupabaseClient? client = widget.dependencies.client;
    if (client == null) return;
    final StreamController<RatingRealtimeEvent> events =
        StreamController<RatingRealtimeEvent>.broadcast();
    _ratingEvents = events;
    final RealtimeChannel channel = client.channel('public:board-ratings');
    _ratingChannel = channel;
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'post_ratings',
          callback: (PostgresChangePayload payload) {
            if (_ratingChannel == null) return;
            final RatingRealtimeEvent? event = _mapRatingPayload(payload);
            if (event != null) events.add(event);
          },
        )
        .subscribe();
  }

  /// Maps one `post_ratings` payload onto a typed event. The primary key is
  /// (`post_id`, `user_id`), so delete payloads still carry the affected post.
  RatingRealtimeEvent? _mapRatingPayload(PostgresChangePayload payload) {
    final String eventId = payload.commitTimestamp.toIso8601String();
    final Object? postId =
        payload.newRecord['post_id'] ?? payload.oldRecord['post_id'];
    if (postId == null || postId.toString().isEmpty) return null;
    final Object? userId =
        payload.newRecord['user_id'] ?? payload.oldRecord['user_id'] ?? '';
    final RatingRealtimeKind? kind = switch (payload.eventType) {
      PostgresChangeEvent.insert => RatingRealtimeKind.insert,
      PostgresChangeEvent.update => RatingRealtimeKind.update,
      PostgresChangeEvent.delete => RatingRealtimeKind.delete,
      _ => null,
    };
    if (kind == null) return null;
    return RatingRealtimeEvent(
      eventId: '$eventId:$postId:$userId',
      kind: kind,
      postId: postId.toString(),
    );
  }

  void _selectTab(int index) {
    if (index == _index) {
      // Re-tapping the active tab pops it back to its root.
      _keys[index].currentState?.popUntil((route) => route.isFirst);
      return;
    }
    // Board is index 2: returning to it re-reads the newest page when the
    // last read is stale, so posts created while another tab was open still
    // appear even if realtime was disconnected in between. Reaction, rating
    // and open-thread counts get the same authoritative re-read because a
    // missed realtime event is never replayed.
    if (index == 2) {
      _boardResumeTick.value++;
      unawaited(_refreshBoardIfStale());
    }
    setState(() => _index = index);
  }

  /// Per-tab back handling: pop the active tab's inner routes first; when
  /// already at a tab root, stay in the app (return without popping).
  void _onBack(bool didPop) {
    if (didPop) return;
    final NavigatorState? nav = _keys[_index].currentState;
    if (nav != null && nav.canPop()) {
      nav.pop();
    }
    // Tab root: do nothing — the user stays in the app.
  }

  /// Booking journey chained inside one tab's Navigator: results → seat →
  /// passengers → review → payment. Every step forwards host-owned state
  /// objects built from the selected trip + user input (no fake data); each
  /// screen's own back control pops one step. After a simulated-success
  /// payment the host submits the atomic booking through the deployed
  /// `book-trip` Edge Function (F07) with a UUID idempotency key, then
  /// pushes the ticket route with the confirmed [TicketData]. Failures land
  /// on an explicit error screen — a ticket is never fabricated.
  /// P10 seam: the next upcoming booking for the Home card.
  ///
  /// Reads the signed-in user's own booking rows, resolves the earliest
  /// still-upcoming trip (departure after now) plus its station labels and
  /// seat codes, and maps them onto [UpcomingBooking]. Returns null only when
  /// there is genuinely no upcoming booking; transport/query failures
  /// propagate so the card renders its honest load-failure state instead of
  /// claiming "no bookings".
  Future<UpcomingBooking?> _loadNextUpcomingBooking(String uid) async {
    final rows = await widget.dependencies.historyFor(uid).listOwned(uid);
    final active = rows.where((BookingSummary b) => b.isActive).toList();
    if (active.isEmpty) return null;

    final DateTime now = DateTime.now();
    final candidates = <({BookingSummary booking, Trip trip})>[];
    for (final BookingSummary booking in active) {
      final Trip? trip = await widget.dependencies.fetchTripById(
        booking.tripId,
      );
      if (trip == null || !trip.active) continue;
      if (!trip.departureAt.isAfter(now)) continue;
      candidates.add((booking: booking, trip: trip));
    }
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => a.trip.departureAt.compareTo(b.trip.departureAt));

    final next = candidates.first;
    final Station? origin = await widget.dependencies.fetchStationById(
      next.trip.originStationId,
    );
    final Station? destination = await widget.dependencies.fetchStationById(
      next.trip.destinationStationId,
    );
    final List<String> seatCodes = await widget.dependencies
        .fetchBookingSeatCodes(next.booking.id);

    return UpcomingBooking(
      reference: displayReferenceForBookingId(next.booking.id),
      originLabel: _stationLabel(origin),
      destinationLabel: _stationLabel(destination),
      serviceLabel: next.trip.trainName,
      departureAt: next.trip.departureAt,
      arrivalAt: next.trip.arrivalAt,
      seatCodes: seatCodes,
    );
  }

  /// Station name for a journey label; falls back to its code, then `--`.
  static String _stationLabel(Station? station) {
    if (station == null) return '--';
    if (station.name.trim().isNotEmpty) return station.name.trim();
    return station.code;
  }

  void _openSeatSelection({required int tab, required Trip trip}) {
    final SeatSelectionState seats = SeatSelectionState(
      tripId: trip.id,
      fetchSeats: widget.dependencies.seatFetcher,
    );
    // Consumer gate (proven on the emulator): the header rendered "-- / --"
    // because the trip model carries station UUIDs. Resolve to code + name
    // here, exactly like the ticket labels below — never a raw id on screen.
    final String originCode = _searchState.stationCode(trip.originStationId);
    final String originName = _searchState.stationName(trip.originStationId);
    final String destinationCode = _searchState.stationCode(
      trip.destinationStationId,
    );
    final String destinationName = _searchState.stationName(
      trip.destinationStationId,
    );
    _keys[tab].currentState?.pushNamed(
      AppRoutes.seatSelection,
      arguments: SeatRouteArgs(
        trip: trip,
        state: seats,
        originCode: originCode,
        originName: originName,
        destinationCode: destinationCode,
        destinationName: destinationName,
        onContinue: (List<String> seatCodes) {
          final PassengerFormState form = PassengerFormState(
            seatCodes: seatCodes,
            fareBdt: trip.fareBdt,
          );
          _keys[tab].currentState?.pushNamed(
            AppRoutes.passengerDetails,
            arguments: PassengerRouteArgs(
              formState: form,
              journey: JourneyLabels(
                trainName: trip.trainName,
                originCode: originCode,
                originName: originName,
                destinationCode: destinationCode,
                destinationName: destinationName,
                dateLabel: formatJourneyDate(trip.departureAt),
                departureLabel: formatTime12(trip.departureAt),
                arrivalLabel: formatTime12(trip.arrivalAt),
                durationLabel: formatDuration(trip.departureAt, trip.arrivalAt),
              ),
              onContinue: (List<Passenger> _) {
                _keys[tab].currentState?.pushNamed(
                  AppRoutes.review,
                  arguments: ReviewRouteArgs(
                    formState: form,
                    journey: JourneyLabels(
                      trainName: trip.trainName,
                      originCode: originCode,
                      originName: originName,
                      destinationCode: destinationCode,
                      destinationName: destinationName,
                      dateLabel: formatJourneyDate(trip.departureAt),
                      departureLabel: formatTime12(trip.departureAt),
                      arrivalLabel: formatTime12(trip.arrivalAt),
                      durationLabel: formatDuration(
                        trip.departureAt,
                        trip.arrivalAt,
                      ),
                    ),
                    onEditJourney: () => _keys[tab].currentState?.popUntil(
                      (route) => route.isFirst,
                    ),
                    onEditPassengers: () => _keys[tab].currentState?.pop(),
                    onConfirm: () {
                      // UUID idempotency key: the Edge rejects the legacy
                      // `pay-<microseconds>` simulation keys, and retries of
                      // this payment reuse the same key (server-side
                      // idempotency — a retry never double-books).
                      final PaymentState paymentState = PaymentState(
                        requestId: const Uuid().v4(),
                        totalBdt: form.totalBdt,
                        fareBreakdown: form.fareBreakdown,
                      );
                      _keys[tab].currentState?.pushNamed(
                        AppRoutes.payment,
                        arguments: PaymentRouteArgs(
                          formState: form,
                          paymentState: paymentState,
                          onSucceeded: () async {
                            if (_bookingSubmitInFlight) return;
                            _bookingSubmitInFlight = true;
                            final nav = _keys[tab].currentState;
                            if (nav == null) {
                              _bookingSubmitInFlight = false;
                              return;
                            }
                            // Captured before any await: the failure path
                            // below runs after awaits and must not touch a
                            // context across the gap.
                            final messenger = ScaffoldMessenger.of(nav.context);
                            try {
                              final String bookingId = await widget.dependencies
                                  .submitBooking(
                                    tripId: trip.id,
                                    requestId: paymentState.requestId,
                                    passengerNames: <String>[
                                      for (final Passenger p in form.passengers)
                                        p.name,
                                    ],
                                    seatCodes: List<String>.of(form.seatCodes),
                                    simulateSuccess: true,
                                  );
                              // Replace the review + payment screens: the
                              // booking is already submitted, so letting the
                              // passenger walk back into a finished payment
                              // screen is a dead end. Back from the ticket
                              // returns to the tab root instead.
                              nav.pushNamedAndRemoveUntil(
                                AppRoutes.ticket,
                                (Route<dynamic> route) => route.isFirst,
                                arguments: TicketRouteArgs(
                                  ticket: TicketData.fromForm(
                                    form: form,
                                    bookingReference:
                                        displayReferenceForBookingId(bookingId),
                                    trainLabel: trip.trainName,
                                    // Consumer gate: the trip model only
                                    // carries station UUIDs, so resolve them
                                    // to code + name here (never print a raw
                                    // id on a ticket) and format the
                                    // departure for humans (never ISO-8601).
                                    fromLabel:
                                        '${_searchState.stationCode(trip.originStationId)} — ${_searchState.stationName(trip.originStationId)}',
                                    toLabel:
                                        '${_searchState.stationCode(trip.destinationStationId)} — ${_searchState.stationName(trip.destinationStationId)}',
                                    departLabel:
                                        '${formatJourneyDate(trip.departureAt)} — ${formatTime12(trip.departureAt)}',
                                  ),
                                ),
                              );
                            } on BookingSubmitException catch (e) {
                              // Genuine failure: taken seats refresh from
                              // live inventory, then the user is back on
                              // the payment screen with a plain-language
                              // reason (already humanized by
                              // BookingSubmitException.message). No ticket
                              // is fabricated on any path, and no
                              // dead-end "setup" screen is shown.
                              if (e.code == 'SEAT_UNAVAILABLE') {
                                await seats.revalidate();
                              }
                              nav.pop();
                              messenger.showSnackBar(
                                SnackBar(content: Text(e.message)),
                              );
                            } catch (_) {
                              // Transport/timeout or unexpected Edge failure:
                              // no ticket exists and the cause is not useful to
                              // a passenger. Return to review with honest copy.
                              nav.pop();
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    "The booking couldn't be completed. "
                                    'Check your connection and try again.',
                                  ),
                                ),
                              );
                            } finally {
                              _bookingSubmitInFlight = false;
                            }
                          },
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _boardResumeTick.dispose();
    // Tear down realtime first so no late event touches the feed: stop the
    // channels, close the event bridges, then dispose the dedupe seam.
    final SupabaseClient? client = widget.dependencies.client;
    final RealtimeChannel? channel = _boardChannel;
    _boardChannel = null;
    if (channel != null && client != null) {
      unawaited(client.removeChannel(channel));
    }
    final RealtimeChannel? comments = _commentChannel;
    _commentChannel = null;
    if (comments != null && client != null) {
      unawaited(client.removeChannel(comments));
    }
    final RealtimeChannel? reactions = _reactionChannel;
    _reactionChannel = null;
    if (reactions != null && client != null) {
      unawaited(client.removeChannel(reactions));
    }
    final RealtimeChannel? ratings = _ratingChannel;
    _ratingChannel = null;
    if (ratings != null && client != null) {
      unawaited(client.removeChannel(ratings));
    }
    final RealtimeChannel? attachments = _attachmentChannel;
    _attachmentChannel = null;
    if (attachments != null && client != null) {
      unawaited(client.removeChannel(attachments));
    }
    final RealtimeChannel? hides = _hideChannel;
    _hideChannel = null;
    _hideTopicUid = null;
    if (hides != null && client != null) {
      unawaited(client.removeChannel(hides));
    }
    unawaited(_boardEvents?.close());
    _boardEvents = null;
    unawaited(_commentEvents?.close());
    _commentEvents = null;
    unawaited(_reactionEvents?.close());
    _reactionEvents = null;
    unawaited(_ratingEvents?.close());
    _ratingEvents = null;
    unawaited(_boardRealtime.dispose());
    widget.dependencies.auth.removeListener(_onAuthChanged);
    _searchState.dispose();
    _boardFeed.dispose();
    super.dispose();
  }

  /// Signed-in uid, or null when logged out.
  String? get _uid => widget.dependencies.auth.user?.id;

  @override
  Widget build(BuildContext context) {
    final String? uid = _uid;
    final ModerationService? moderation = widget.dependencies.moderation;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) => _onBack(didPop),
      child: Scaffold(
        body: IndexedStack(
          index: _index,
          children: [
            _TabBodyEntrance(
              active: _index == 0,
              child: _TabNavigator(
                navigatorKey: _keys[0],
                dependencies: widget.dependencies,
                root: HomeSearchScreen(
                  state: _searchState,
                  // P10: real session for the personalised greeting, a
                  // device-persistent recent-search history, and the next
                  // upcoming booking read through the SAME repository the
                  // Bookings tab uses (no fabricated rows).
                  auth: widget.dependencies.auth,
                  recentSearches: SharedPreferencesRecentSearchStore(),
                  loadUpcomingBooking: uid == null
                      ? null
                      : () => _loadNextUpcomingBooking(uid),
                  onViewBooking: () =>
                      _keys[1].currentState?.pushNamed(AppRoutes.history),
                  onSignIn: uid == null
                      ? () => _keys[0].currentState?.pushNamed(AppRoutes.login)
                      : null,
                  onSearchSubmitted: () {
                    _keys[0].currentState?.pushNamed(
                      AppRoutes.searchResults,
                      arguments: SearchResultsArgs(
                        state: _searchState,
                        onSelectTrip: (Trip trip) {
                          if (uid == null) {
                            final NavigatorState? host = _keys[0].currentState;
                            if (host != null) {
                              ScaffoldMessenger.of(host.context).showSnackBar(
                                const SnackBar(
                                  content: Text('Sign in to book a seat.'),
                                ),
                              );
                              host.pushNamed(AppRoutes.login);
                            }
                            return;
                          }
                          _openSeatSelection(tab: 0, trip: trip);
                        },
                      ),
                    );
                  },
                  onStationGuideTap: () {
                    _keys[0].currentState?.pushNamed(AppRoutes.guide);
                  },
                  onOpenOfficialTimetable: () {
                    _keys[0].currentState?.push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) =>
                            OfficialTimetableScreen(
                              repository: _officialTimetable,
                            ),
                      ),
                    );
                  },
                  onOpenCourseGuide: _openCourseGuide,
                ),
              ),
            ),
            _TabBodyEntrance(
              active: _index == 1,
              child: _TabNavigator(
                navigatorKey: _keys[1],
                dependencies: widget.dependencies,
                root: uid == null
                    ? SignInRequiredScreen(
                        title: 'Bookings',
                        onSignIn: () =>
                            _keys[1].currentState?.pushNamed(AppRoutes.login),
                      )
                    : BookingHistoryScreen(
                        repository: widget.dependencies.historyFor(uid),
                        ownerId: uid,
                        onFindTrain: () => _selectTab(0),
                      ),
              ),
            ),
            _TabBodyEntrance(
              active: _index == 2,
              child: _TabNavigator(
                navigatorKey: _keys[2],
                dependencies: widget.dependencies,
                root: BoardFeedScreen(
                  feed: _boardFeed,
                  imageUrlFor: widget.dependencies.boardImageUrl,
                  // F13b engagement seams: per-post reactions/ratings fed by
                  // the production closures; signed-out readers (uid null)
                  // see aggregates read-only.
                  currentUserId: uid,
                  fetchReactions: widget.dependencies.fetchBoardReactions,
                  upsertReaction: widget.dependencies.upsertBoardReaction,
                  deleteReaction: widget.dependencies.deleteBoardReaction,
                  fetchRatings: widget.dependencies.fetchBoardRatings,
                  upsertRating: widget.dependencies.upsertBoardRating,
                  deleteRating: widget.dependencies.deleteBoardRating,
                  // Comments seams: per-post threads fed by the production
                  // closures; signed-out readers (uid null) see rows
                  // read-only.
                  fetchComments: widget.dependencies.fetchComments,
                  addComment: widget.dependencies.addCommentRow,
                  deleteComment: widget.dependencies.deleteCommentRow,
                  addReply: widget.dependencies.addCommentReplyRow,
                  updateComment: widget.dependencies.updateCommentRow,
                  onReportComment: _reportComment,
                  // Cross-client live board: same-table channels mapped in
                  // initState; null when no client (tests/unwired hosts).
                  commentEvents: _commentEvents?.stream,
                  reactionEvents: _reactionEvents?.stream,
                  ratingEvents: _ratingEvents?.stream,
                  refreshSignal: _boardResumeTick,
                  // P42: attachments, safe author identity, share/copy/report
                  // and the public profile page.
                  resolveAttachmentUrl: widget.dependencies.boardAttachmentUrl,
                  openExternal: openExternalHttps,
                  onShare: _sharePost,
                  onCopyLink: _copyPostLink,
                  onReportPost: _reportPost,
                  // P43 card menu: the card shows author actions (edit/delete)
                  // for your own posts and reader actions (hide/report/block)
                  // for everyone else's, using `currentUserId` above.
                  onEditPost: _editPost,
                  onDeletePost: _deletePost,
                  onHidePost: _hidePost,
                  onBlockAuthor: _blockAuthor,
                  onOpenProfile: _openProfile,
                  onCompose: () async {
                    final NavigatorState? navigator = _keys[2].currentState;
                    if (navigator == null) return;
                    final ScaffoldMessengerState messenger =
                        ScaffoldMessenger.of(context);
                    final bool? posted = await navigator.pushNamed<bool>(
                      AppRoutes.boardCompose,
                      arguments: BoardComposeRouteArgs(userId: uid),
                    );
                    // The composer closes itself only after a successful
                    // publish, so a `true` result is a trustworthy signal even
                    // when the realtime channel is down.
                    if (posted != true || !mounted) return;
                    unawaited(_boardFeed.refresh());
                    messenger.showSnackBar(
                      const SnackBar(content: Text('Post published')),
                    );
                  },
                  onOpenMyPosts: uid == null
                      ? null
                      : () {
                          final BuildContext? context = _keys[2].currentContext;
                          if (context == null) {
                            return;
                          }
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (BuildContext routeContext) =>
                                  buildMyPostsScreen(
                                    dependencies: widget.dependencies,
                                    userId: uid,
                                    copyText: (String text) async {
                                      await Clipboard.setData(
                                        ClipboardData(text: text),
                                      );
                                      return true;
                                    },
                                    onOpenPost: (Post post) =>
                                        _openPost(post.id ?? ''),
                                    onEditPost: (Post post) async {
                                      final bool saved = await openBoardEditor(
                                        routeContext,
                                        post: post,
                                        userId: uid,
                                        dependencies: widget.dependencies,
                                      );
                                      if (saved) {
                                        unawaited(_boardFeed.refresh());
                                      }
                                    },
                                  ),
                            ),
                          );
                        },
                ),
              ),
            ),
            // F16: Profile tab (contract tabs are Home/Bookings/Board/
            // Profile). The Guide lives on Home (guide card) + its own
            // named routes, not as a tab.
            _TabBodyEntrance(
              active: _index == 3,
              child: _TabNavigator(
                navigatorKey: _keys[3],
                dependencies: widget.dependencies,
                root: ProfileScreen(
                  auth: widget.dependencies.auth,
                  telegram: widget.dependencies.telegramVerification,
                  onOpenCourseGuide: _openCourseGuide,
                  onSignIn: uid == null
                      ? () => _keys[3].currentState?.pushNamed(AppRoutes.login)
                      : null,
                  onOpenMyReports: moderation == null
                      ? null
                      : () {
                          _keys[3].currentState?.push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  MyReportsScreen(service: moderation),
                            ),
                          );
                        },
                  onOpenBlockedUsers: moderation == null
                      ? null
                      : () {
                          _keys[3].currentState?.push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  BlockedUsersScreen(service: moderation),
                            ),
                          );
                        },
                  onOpenHiddenPosts: uid == null
                      ? null
                      : () {
                          _keys[3].currentState?.push(
                            MaterialPageRoute<void>(
                              builder: (_) => HiddenPostsScreen(
                                fetch: widget.dependencies.fetchHiddenPosts,
                                unhide: widget.dependencies.unhideBoardPost,
                              ),
                            ),
                          );
                        },
                  onOpenModeration: moderation == null
                      ? null
                      : () {
                          final BuildContext? host = _keys[3].currentContext;
                          if (host == null) return;
                          _openModeration(host, moderation);
                        },
                  onOpenStaffAdmin:
                      moderation == null ||
                          widget.dependencies.staffAdmin == null
                      ? null
                      : () {
                          final BuildContext? host = _keys[3].currentContext;
                          if (host == null) return;
                          _openStaffAdmin(
                            host,
                            widget.dependencies.staffAdmin!,
                          );
                        },
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: _AnimatedBottomNavBar(
          currentIndex: _index,
          onTap: _selectTab,
        ),
      ),
    );
  }
}

/// P09 — the four contract tabs with their unselected and selected icons.
///
/// Every glyph comes from Flutter's built-in Material Icons font (bundled via
/// `uses-material-design: true`, no third-party icon package), and each one
/// names its tab: Home is a house, not a magnifier (search belongs to the
/// search field, not to the tab).
const List<_ShellTab> _shellTabs = <_ShellTab>[
  _ShellTab('Home', Icons.home_outlined, Icons.home),
  _ShellTab(
    'Bookings',
    Icons.confirmation_number_outlined,
    Icons.confirmation_number,
  ),
  _ShellTab('Board', Icons.forum_outlined, Icons.forum),
  _ShellTab('Profile', Icons.person_outline, Icons.person),
];

class _ShellTab {
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  const _ShellTab(this.label, this.icon, this.selectedIcon);
}

/// P09 — animated replacement for the plain `BottomNavigationBar`.
///
/// Selection feedback, matching `28_MOTION_COMPONENT_MATRIX.md`
/// (bottom nav icon select: scale 1.0 -> 1.12, 160 ms; reduced motion: colour
/// only):
///
/// * a teal selection indicator slides between slots (aligned tween, 220 ms),
/// * the selected icon crossfades outline -> filled and scales to 1.12,
/// * every tab is a [PressScale] (0.985 on press, 100 ms) so the tap fires
///   immediately and no animation ever postpones navigation.
///
/// Behaviour kept identical to the previous bar: fixed four items, the same
/// labels, teal selected / grey unselected colour, `onTap` routed to the
/// shell's `_selectTab` (including the re-tap-pops-to-root rule), and the same
/// screen-reader contract (one labelled, `selected`-exposed button per tab,
/// 56 px tall so touch targets stay at or above 48 logical px).
class _AnimatedBottomNavBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;

  const _AnimatedBottomNavBar({
    required this.currentIndex,
    required this.onTap,
  });

  /// Maps a tab index onto an [Alignment] x coordinate in `-1..1`.
  static double _alignmentFor(int index, int count) {
    if (count <= 1) return 0;
    return -1 + (index / (count - 1)) * 2;
  }

  @override
  Widget build(BuildContext context) {
    final bool reduced = ReducedMotion.isReduced(context);
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            // Sliding selection indicator: an aligned tween rather than a
            // rebuild, so only the indicator's position animates.
            SizedBox(
              height: 3,
              child: AnimatedAlign(
                alignment: Alignment(
                  _alignmentFor(currentIndex, _shellTabs.length),
                  0,
                ),
                duration: reduced ? Duration.zero : AppMotion.standard,
                curve: AppMotion.emphasized,
                child: const SizedBox(
                  width: 44,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(AppRadii.pill),
                      ),
                    ),
                    child: SizedBox(height: 3, width: 44),
                  ),
                ),
              ),
            ),
            Row(
              children: <Widget>[
                for (int i = 0; i < _shellTabs.length; i++)
                  _ShellTabButton(
                    tab: _shellTabs[i],
                    index: i,
                    selected: i == currentIndex,
                    onTap: onTap,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One bottom-navigation tab: semantic button, press-scale feedback and the
/// icon/label motion for its selection state.
class _ShellTabButton extends StatelessWidget {
  final _ShellTab tab;
  final int index;
  final bool selected;
  final ValueChanged<int> onTap;

  const _ShellTabButton({
    required this.tab,
    required this.index,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bool reduced = ReducedMotion.isReduced(context);
    final Duration motion = reduced ? Duration.zero : AppMotion.fast;
    final Color color = selected ? AppColors.primary : AppColors.secondaryText;
    final Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AnimatedScale(
          scale: selected ? 1.12 : 1.0,
          duration: motion,
          curve: AppMotion.enter,
          child: AnimatedSwitcher(
            duration: motion,
            switchInCurve: AppMotion.enter,
            switchOutCurve: AppMotion.exit,
            transitionBuilder: (Widget child, Animation<double> animation) {
              return FadeTransition(opacity: animation, child: child);
            },
            child: Icon(
              selected ? tab.selectedIcon : tab.icon,
              key: ValueKey<String>('shell-tab-icon-$index-$selected'),
              size: 24,
              color: color,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.s4),
        Text(
          tab.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.caption.copyWith(
            color: color,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
      ],
    );
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: tab.label,
        child: PressScale(
          onTap: () => onTap(index),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.s8),
              // The outer Semantics node already carries the tab label and
              // state; the visual text/icon are decorative duplicates.
              child: ExcludeSemantics(child: Center(child: content)),
            ),
          ),
        ),
      ),
    );
  }
}

/// P09 — tab-body entrance (matrix: tab content crossfade, 180 ms; instant
/// under reduced motion).
///
/// The shell keeps its [IndexedStack] so each tab's [Navigator] and inner
/// route stack survive a tab switch; wrapping the stack itself in an
/// [AnimatedSwitcher] is impossible because both copies of the tree would hold
/// the same per-tab `GlobalKey<NavigatorState>`. Instead every tab body fades
/// in through this wrapper when it is first shown.
///
/// The fade plays **once per tab** (it is not replayed on rebuilds or on every
/// later selection — the matrix forbids replaying hero motion), which keeps a
/// realtime Board feed from repainting a full-screen layer on every switch.
class _TabBodyEntrance extends StatefulWidget {
  final bool active;
  final Widget child;

  const _TabBodyEntrance({required this.active, required this.child});

  @override
  State<_TabBodyEntrance> createState() => _TabBodyEntranceState();
}

class _TabBodyEntranceState extends State<_TabBodyEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.fast,
  );

  bool _reduced = false;
  bool _played = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = ReducedMotion.isReduced(context);
    _playIfNeeded();
  }

  @override
  void didUpdateWidget(_TabBodyEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active != oldWidget.active) {
      _playIfNeeded();
    }
  }

  void _playIfNeeded() {
    if (_reduced || _played || !widget.active) return;
    _played = true;
    // Start after the frame so the fade always begins from the hidden state
    // instead of flashing the already-visible first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _controller.forward();
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_reduced) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        return Opacity(
          // Keyed so tests can tell the tab entrance apart from state
          // entrances deeper in the tree (same key in each tab is fine:
          // keys only compete among siblings).
          key: const ValueKey<String>('tab-body-entrance'),
          opacity: _controller.value.clamp(0.0, 1.0),
          child: child,
        );
      },
    );
  }
}

/// One tab's nested [Navigator]. The tab root renders directly; deeper pushes
/// resolve through the central [AppRoutes.onGenerateRoute] table WITH the
/// shell's [dependencies] (F19 fix: without them, in-tab pushes of
/// dependency-backed routes like login/history land on the "App dependencies
/// missing" error screen). Unknown names land on the shared error screen,
/// which always has a pop path.
class _TabNavigator extends StatelessWidget {
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget root;
  final AppDependencies dependencies;

  const _TabNavigator({
    required this.navigatorKey,
    required this.root,
    required this.dependencies,
  });

  @override
  Widget build(BuildContext context) {
    return Navigator(
      key: navigatorKey,
      onGenerateRoute: (RouteSettings settings) {
        if (settings.name == Navigator.defaultRouteName) {
          return MaterialPageRoute<void>(builder: (_) => root);
        }
        return AppRoutes.onGenerateRoute(settings, dependencies: dependencies);
      },
    );
  }
}

/// Genuine signed-out gate for account tabs: explains that sign-in is
/// needed and routes to the login screen. Shown only when logged out —
/// never on a happy path.
class SignInRequiredScreen extends StatelessWidget {
  final String title;
  final VoidCallback onSignIn;

  const SignInRequiredScreen({
    super.key,
    required this.title,
    required this.onSignIn,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F7F9),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0E5A66),
        foregroundColor: Colors.white,
        title: Text(title),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.account_circle_outlined,
                size: 48,
                color: Color(0xFF0E5A66),
              ),
              const SizedBox(height: 12),
              const Text(
                'Sign in to continue',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'Your bookings live in your account.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0E5A66),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: onSignIn,
                child: const Text(
                  'Sign in',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
