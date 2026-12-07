import 'package:flutter/material.dart';

import '../features/ai/key/byok_vault.dart';
import '../features/ai/rewrite/rewrite_launcher.dart';
import '../features/board/media/board_attachment_picker.dart';
import '../features/board/media/board_image_picker.dart';
import '../features/board/post/compose_screen.dart';
import '../features/board/post/post.dart';
import '../features/board/post/post_compose_state.dart';
import 'dependencies.dart';
import 'routes.dart';

/// Board compose flow host (F02 wired, F12 image picker live).
///
/// Owns a [PostComposeState], the body controller and the BYOK vault, and is
/// the ONLY place in the app that wires B11's `launchRewrite` seam. One route,
/// one screen: the editor, attachments, Improve wording and Post all live in
/// [BoardComposeScreen], so publishing pops straight back to the feed instead
/// of revealing a second, stale "New post" screen.
class BoardComposeHost extends StatefulWidget {
  /// Current author uid. Null keeps the draft + AI helper usable and shows a
  /// sign-in note while publishing stays disabled.
  final String? userId;

  /// App composition. Null keeps the old throwing closures (widget tests).
  final AppDependencies? dependencies;

  const BoardComposeHost({super.key, this.userId, this.dependencies});

  @override
  State<BoardComposeHost> createState() => _BoardComposeHostState();
}

class _BoardComposeHostState extends State<BoardComposeHost> {
  late final PostComposeState _compose = PostComposeState();
  late final TextEditingController _draft = TextEditingController(
    text: _compose.body,
  );
  // Vault scoped to the signed-in author so two accounts on one device
  // never share key material.
  late final ByokVault _vault = ByokVault(
    backend: SecureStorageBackend(),
    accountId: widget.userId,
  );

  @override
  void dispose() {
    _draft.dispose();
    _compose.dispose();
    super.dispose();
  }

  /// B11 seam: suggestion flows back ONLY through `onAccepted`, which inserts
  /// it into the shared controller (the editor the user is looking at).
  Future<void> _improveWording() async {
    await launchRewrite(
      context,
      vault: _vault,
      initialDraft: _draft.text,
      onAccepted: (String suggestion) {
        _draft.text = suggestion;
        _compose.setBody(suggestion);
      },
    );
  }

  /// Successful publish: clear the draft so reopening starts blank, then pop
  /// the composer so the feed is the visible screen again. The route returns
  /// `true` so the feed can refresh and confirm.
  void _onPosted() {
    _compose.resetForNewPost();
    _draft.clear();
    if (mounted) Navigator.of(context).pop(true);
  }

  void _openKeySetup() {
    Navigator.of(context).pushNamed(AppRoutes.keySetup);
  }

  // Test-only fallbacks when no dependencies were injected: throw
  // explicitly instead of faking a published post.
  static Future<Post> _unwiredPost({
    required String userId,
    required String body,
  }) => throw UnimplementedError(
    'Board submit needs AppDependencies (see board_compose_host.dart).',
  );

  static Future<void> _unwiredUpload(
    String path,
    List<int> bytes,
  ) => throw UnimplementedError(
    'Board image upload needs AppDependencies (see board_compose_host.dart).',
  );

  static Future<void> _unwiredDelete(String postId) => throw UnimplementedError(
    'Board cleanup needs AppDependencies (see board_compose_host.dart).',
  );

  @override
  Widget build(BuildContext context) {
    final bool canSubmit =
        widget.userId != null && widget.userId!.trim().isNotEmpty;
    final AppDependencies? dependencies = widget.dependencies;
    return BoardComposeScreen(
      compose: _compose,
      userId: widget.userId ?? '',
      newUuid: () => DateTime.now().microsecondsSinceEpoch.toString(),
      createPost: dependencies?.createBoardPost ?? _unwiredPost,
      uploadBytes: dependencies?.uploadBoardImage ?? _unwiredUpload,
      deletePost: dependencies?.deleteBoardPost ?? _unwiredDelete,
      deleteObject: dependencies?.deleteBoardObject,
      updatePostImage: dependencies?.updateBoardPostImage,
      pickImageBytes: boardGalleryPicker(),
      pickAttachment: dependencies == null ? null : pickBoardAttachment,
      uploadAttachment: dependencies?.uploadBoardAttachment,
      insertAttachment: dependencies?.insertBoardAttachment,
      bodyController: _draft,
      canSubmit: canSubmit,
      onImproveWording: _improveWording,
      onOpenAiSettings: _openKeySetup,
      onDone: _onPosted,
    );
  }
}
