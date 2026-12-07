import 'package:flutter/material.dart';

import '../media/board_attachment_picker.dart';
import '../media/board_image_picker.dart';
import '../media/post_attachment.dart';
import '../media/post_media.dart';
import 'compose_attachment.dart';
import 'edit_attachment.dart';
import 'post.dart';
import 'post_compose_state.dart';
import 'post_delete.dart';
import 'post_media_cleanup.dart';

/// Compose screen for one Journey Board post (packet A07, R-13).
///
/// Visual tokens per `design/UI_VISUAL_SPEC.md`: page bg `#F4F7F9`, teal
/// header block (`#0E5A66`) with rounded bottom corners, white cards
/// (radius 16), teal primary button (radius 12), danger red `#E5484D`
/// for the orphan-delete action.
///
/// Image bytes arrive through [pickImageBytes] (method channel-agnostic
/// picker callback owned by the caller); this screen never touches
/// platform channels or picker packages directly. All server effects come
/// from the injected [createPost]/[uploadBytes]/[deletePost] functions via
/// [compose]; there are no Supabase calls in this slice.
class BoardComposeScreen extends StatefulWidget {
  /// Compose state (owned by the caller).
  final PostComposeState compose;

  /// Current author uid (first segment of the owned storage path).
  final String userId;

  /// Supplies the random object-name segment for the image path.
  final String Function() newUuid;

  /// Injected row insert (hosted Supabase in production, fake in tests).
  final CreatePostRow createPost;

  /// Injected byte upload (hosted Storage in production, fake in tests).
  final UploadBytes uploadBytes;

  /// Injected row delete for orphan cleanup.
  final DeletePostRow deletePost;

  /// Injected object delete for best-effort orphan cleanup (optional).
  final DeleteObject? deleteObject;

  /// Injected image-link update: persists the uploaded object path onto the
  /// post row (`image_path`) after a successful upload (optional until the
  /// coordinator wires it — without it photos upload but never display).
  final UpdatePostImage? updatePostImage;

  /// Method channel-agnostic image picker: returns picked bytes or null
  /// when the user cancels. Null hides the attach button.
  final Future<List<int>?> Function()? pickImageBytes;

  /// P42 multi-format picker (photo/video/document). Null hides the P42
  /// attachment row and keeps the legacy single-photo flow.
  final PickBoardAttachment? pickAttachment;

  /// P42 byte upload with the declared content type (hosted Storage).
  final UploadAttachmentBytes? uploadAttachment;

  /// P42 attachment-row insert (`public.post_attachments`).
  final InsertAttachmentRow? insertAttachment;

  /// P43 post-body update (author edit). Required for edit mode.
  final UpdatePostRow? updatePost;

  /// P43 attachment-row delete (published attachment removed in an edit).
  final DeleteAttachmentRow? deleteAttachment;

  /// P43 attachment-row insert with an explicit `position`.
  final InsertPositionedAttachmentRow? insertPositionedAttachment;

  /// P43 reorder RPC (`reorder_post_attachments`).
  final ReorderAttachments? reorderAttachments;

  /// P43 retryable media cleanup queue (optional; without it a failed object
  /// delete is reported as pending and retried only when wired).
  final InsertMediaCleanupRow? enqueueMediaCleanup;

  /// Called once a full submit (row, plus image if attached) succeeds.
  final VoidCallback? onDone;

  /// Host-owned body controller. When null the screen owns one, seeded from
  /// [PostComposeState.body]. Sharing the controller lets an accepted AI
  /// rewrite update the text the user is actually looking at.
  final TextEditingController? bodyController;

  /// False keeps the editor and AI helper usable but disables publishing
  /// (signed-out draft mode).
  final bool canSubmit;

  /// Opens the AI rewrite sheet. Null hides the "Improve wording" action.
  final VoidCallback? onImproveWording;

  /// Opens the AI key settings. Null hides the settings shortcut.
  final VoidCallback? onOpenAiSettings;

  const BoardComposeScreen({
    super.key,
    required this.compose,
    required this.userId,
    required this.newUuid,
    required this.createPost,
    required this.uploadBytes,
    required this.deletePost,
    this.deleteObject,
    this.updatePostImage,
    this.pickImageBytes,
    this.pickAttachment,
    this.uploadAttachment,
    this.insertAttachment,
    this.updatePost,
    this.deleteAttachment,
    this.insertPositionedAttachment,
    this.reorderAttachments,
    this.enqueueMediaCleanup,
    this.onDone,
    this.bodyController,
    this.canSubmit = true,
    this.onImproveWording,
    this.onOpenAiSettings,
  });

  @override
  State<BoardComposeScreen> createState() => _BoardComposeScreenState();
}

class _BoardComposeScreenState extends State<BoardComposeScreen> {
  TextEditingController? _ownedBody;

  /// The visible editor controller: host-owned when provided (so an accepted
  /// AI suggestion updates the visible text), otherwise created here from the
  /// draft body.
  TextEditingController get _body =>
      widget.bodyController ??
      (_ownedBody ??= TextEditingController(text: widget.compose.body));

  @override
  void dispose() {
    _ownedBody?.dispose();
    super.dispose();
  }

  /// True when leaving now would throw away unsaved input. Edit mode compares
  /// against the published body so a simple back-out of an unchanged post does
  /// not nag.
  bool get _isDirty {
    final PostComposeState compose = widget.compose;
    if (compose.isEditing) {
      final String original = (compose.editingPost?.body ?? '').trim();
      return compose.body.trim() != original ||
          compose.removedEditAttachments.isNotEmpty ||
          compose.editSlots.any((EditAttachmentSlot slot) => !slot.isPublished);
    }
    return _body.text.trim().isNotEmpty ||
        compose.attachments.isNotEmpty ||
        compose.media.hasBytes;
  }

  /// Asks before discarding a draft. Returns true when the user chose to leave.
  Future<bool> _confirmDiscard() async {
    final bool editing = widget.compose.isEditing;
    final bool? discard = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text(editing ? 'Discard changes?' : 'Discard this post?'),
        content: Text(
          editing
              ? 'Your changes will not be saved.'
              : 'Your draft and attachments will be lost.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return discard == true;
  }

  /// Header back action: confirm only when there is something to lose.
  Future<void> _onBack() async {
    if (_isDirty && !await _confirmDiscard()) return;
    if (mounted) Navigator.of(context).pop();
  }

  /// Runs the injected picker and attaches validated bytes.
  ///
  /// Cancel (null/empty pick) is a silent no-op. Permission denial shows an
  /// honest settings message; rejected files show the validation reason;
  /// unexpected picker failures show a retry SnackBar. Bytes are attached
  /// only after [validateBoardImageBytes] passes, so oversize/non-image
  /// picks never reach the F11 upload seam.
  Future<void> _pick() async {
    final pick = widget.pickImageBytes;
    if (pick == null) return;
    late final List<int>? bytes;
    try {
      bytes = await pick();
    } on BoardImageDeniedException catch (e) {
      if (mounted) _showPickError(e.message, retry: false);
      return;
    } on BoardImageRejectedException catch (e) {
      if (mounted) _showPickError(e.message, retry: true);
      return;
    } catch (_) {
      // Consumer gate: the raw platform error never reaches the UI.
      if (mounted) {
        _showPickError(
          "Couldn't open the photo picker. Retry or continue without a photo.",
          retry: true,
        );
      }
      return;
    }
    if (bytes == null || bytes.isEmpty) return;
    final validation = validateBoardImageBytes(bytes);
    if (validation != null) {
      if (mounted) _showPickError(validation, retry: true);
      return;
    }
    widget.compose.attachImageBytes(bytes);
  }

  /// Honest picker-failure notice. Denials point at app settings (retry
  /// cannot help); other failures offer a Retry action re-running [_pick].
  void _showPickError(String message, {required bool retry}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: retry ? SnackBarAction(label: 'Retry', onPressed: _pick) : null,
      ),
    );
  }

  Future<void> _submit() async {
    if (widget.compose.isEditing) {
      await _saveEdit();
      return;
    }
    final bool p42 =
        widget.uploadAttachment != null && widget.insertAttachment != null;
    if (!p42) {
      final ok = await widget.compose.submit(
        userId: widget.userId,
        newUuid: widget.newUuid,
        createPost: widget.createPost,
        uploadBytes: widget.uploadBytes,
        updatePostImage: widget.updatePostImage,
      );
      if (ok && mounted) widget.onDone?.call();
      return;
    }
    final bool ok = widget.compose.createdPost == null
        ? await widget.compose.submitWithAttachments(
            userId: widget.userId,
            newUuid: widget.newUuid,
            createPost: widget.createPost,
            uploadAttachment: widget.uploadAttachment!,
            insertAttachment: widget.insertAttachment!,
          )
        : await widget.compose.retryFailedAttachments(
            userId: widget.userId,
            newUuid: widget.newUuid,
            uploadAttachment: widget.uploadAttachment!,
            insertAttachment: widget.insertAttachment!,
          );
    if (ok && mounted) widget.onDone?.call();
  }

  /// True when every seam the edit save needs is wired.
  bool get _editWired =>
      widget.updatePost != null &&
      widget.deleteAttachment != null &&
      widget.uploadAttachment != null &&
      widget.insertPositionedAttachment != null &&
      widget.reorderAttachments != null;

  /// Saves the edit through the injected seams and closes on success.
  Future<void> _saveEdit() async {
    if (!_editWired) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              "Editing isn't available right now. Please try again later.",
            ),
          ),
        );
      }
      return;
    }
    final bool ok = await widget.compose.saveEdit(
      updatePost: widget.updatePost!,
      deleteAttachment: widget.deleteAttachment!,
      uploadAttachment: widget.uploadAttachment!,
      insertAttachment: widget.insertPositionedAttachment!,
      reorderAttachments: widget.reorderAttachments!,
      newUuid: widget.newUuid,
      deleteObject: widget.deleteObject,
      enqueueCleanup: widget.enqueueMediaCleanup,
    );
    if (!ok || !mounted) return;
    // A reorder failure still saved the text/media; say so instead of popping
    // and hiding the note the state just set.
    final String? warning = widget.compose.editWarning;
    if (warning != null) {
      await showDialog<void>(
        context: context,
        builder: (BuildContext ctx) => AlertDialog(
          title: const Text('Saved with a note'),
          content: Text(warning),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      if (!mounted) return;
    }
    widget.onDone?.call();
  }

  /// Removes one edit slot. A published attachment is confirmed first: the
  /// dialog states that its file is removed when the edit is saved.
  Future<void> _removeEditSlot(int index) async {
    final List<EditAttachmentSlot> slots = widget.compose.editSlots;
    if (index < 0 || index >= slots.length) return;
    final EditAttachmentSlot slot = slots[index];
    if (slot.isPublished) {
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => AlertDialog(
          title: const Text('Remove attachment?'),
          content: const Text(
            'This attachment is already published. It will be removed from '
            'the post when you save.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Keep it'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    widget.compose.removeEditAttachmentAt(index);
  }

  /// P42: picks one file (photo, video or document) and validates it before
  /// anything is uploaded. Cancel is a silent no-op; a rejected file shows the
  /// honest reason; a platform failure shows a retry notice.
  Future<void> _pickP42(BoardPickSource source) async {
    final PickBoardAttachment? pick = widget.pickAttachment;
    if (pick == null) return;
    late final PickedBoardFile? file;
    try {
      file = await pick(source);
    } on BoardAttachmentRejectedException catch (e) {
      if (mounted) _showPickError(e.message, retry: true);
      return;
    } catch (_) {
      if (mounted) {
        _showPickError(
          "Couldn't open the file picker. Retry or post without it.",
          retry: true,
        );
      }
      return;
    }
    if (file == null) return;
    final String? error = widget.compose.isEditing
        ? widget.compose.addEditPickedAttachment(file)
        : widget.compose.addPickedAttachment(file);
    if (error != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
  }

  /// P42: adds one external HTTPS link (video providers get an embed later).
  Future<void> _addLink() async {
    final TextEditingController controller = TextEditingController();
    final String? value = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Attach a link'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'https://…',
            border: OutlineInputBorder(),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Attach'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null) return;
    final String? error = widget.compose.isEditing
        ? widget.compose.addEditLinkAttachment(value)
        : widget.compose.addLinkAttachment(value);
    if (error != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
  }

  /// Upload-state label shown next to the picked photo.
  String _uploadLabel(UploadState state) {
    switch (state) {
      case UploadState.local:
        return 'Preview only — not uploaded';
      case UploadState.uploading:
        return 'Uploading…';
      case UploadState.uploaded:
        return 'Uploaded';
      case UploadState.failed:
        return 'Upload failed';
    }
  }

  /// Human-readable photo size ("840 KB", "1.4 MB") instead of raw bytes.
  String _sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// P43 attachment rows for the edit composer: published rows keep their
  /// label, new picks show their local state, and every row has remove plus
  /// move up/down. Removal of a published row is confirmed in
  /// [_removeEditSlot].
  List<Widget> _editAttachmentSection(PostComposeState compose) {
    if (compose.editSlots.isEmpty) return const <Widget>[];
    final bool enabled = !compose.savingEdit && !compose.submitting;
    return <Widget>[
      const SizedBox(height: 10),
      for (int i = 0; i < compose.editSlots.length; i++)
        _EditAttachmentTile(
          key: ValueKey<String>(compose.editSlots[i].key),
          slot: compose.editSlots[i],
          enabled: enabled,
          onRemove: () => _removeEditSlot(i),
          onUp: i == 0 ? null : () => compose.moveEditAttachment(i, i - 1),
          onDown: i == compose.editSlots.length - 1
              ? null
              : () => compose.moveEditAttachment(i, i + 1),
        ),
      const SizedBox(height: 4),
      Text(
        '${compose.editSlots.length} of '
        '$postAttachmentMaxPerPost attachments',
        style: const TextStyle(fontSize: 11, color: Color(0xFF5B6B73)),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.compose,
      builder: (context, _) {
        final compose = widget.compose;
        final bool canPublish =
            widget.canSubmit &&
            !compose.submitting &&
            !compose.savingEdit &&
            !(compose.isEditing && !_editWired) &&
            (compose.isEditing ||
                compose.body.trim().isNotEmpty ||
                compose.attachments.isNotEmpty);
        return PopScope(
          // System back asks before throwing away unsaved input; the header
          // button below asks through the same dialog.
          canPop: !_isDirty && !compose.submitting && !compose.savingEdit,
          onPopInvokedWithResult: (bool didPop, Object? result) async {
            if (didPop) return;
            if (compose.submitting || compose.savingEdit) {
              // Never hide an in-flight publish: the result would land after
              // the screen is gone and the user would get no feedback.
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Finishing your post…')),
              );
              return;
            }
            if (await _confirmDiscard() && context.mounted) {
              Navigator.of(context).pop();
            }
          },
          child: Scaffold(
            backgroundColor: const Color(0xFFF4F7F9),
            body: Column(
              children: [
                Container(
                  width: double.infinity,
                  // Status-bar aware instead of a magic 48 so notches and
                  // landscape do not clip the title.
                  padding: EdgeInsets.fromLTRB(
                    16,
                    MediaQuery.paddingOf(context).top + 12,
                    16,
                    20,
                  ),
                  decoration: const BoxDecoration(
                    color: Color(0xFF0E5A66),
                    borderRadius: BorderRadius.vertical(
                      bottom: Radius.circular(24),
                    ),
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        onPressed: compose.submitting || compose.savingEdit
                            ? null
                            : _onBack,
                        icon: const Icon(
                          Icons.chevron_left,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        compose.isEditing ? 'Edit post' : 'New post',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (!widget.canSubmit) ...[
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF4E5),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            'Sign in to publish. You can still write a draft and '
                            'use Improve wording.',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x14000000),
                              blurRadius: 8,
                              offset: Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: _body,
                              minLines: 6,
                              maxLines: 12,
                              maxLength: Post.maxBodyLength,
                              textCapitalization: TextCapitalization.sentences,
                              onChanged: compose.setBody,
                              decoration: InputDecoration(
                                hintText: 'Share a station tip…',
                                errorText: compose.bodyError,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                            if (widget.onImproveWording != null)
                              Row(
                                children: <Widget>[
                                  TextButton.icon(
                                    onPressed:
                                        compose.submitting || compose.savingEdit
                                        ? null
                                        : widget.onImproveWording,
                                    icon: const Icon(
                                      Icons.auto_fix_high_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Improve wording'),
                                  ),
                                  const Spacer(),
                                  if (widget.onOpenAiSettings != null)
                                    IconButton(
                                      tooltip: 'AI key settings',
                                      onPressed: widget.onOpenAiSettings,
                                      icon: const Icon(
                                        Icons.settings_outlined,
                                        size: 20,
                                      ),
                                    ),
                                ],
                              ),
                            const SizedBox(height: 12),
                            if (widget.pickImageBytes != null &&
                                widget.pickAttachment == null)
                              OutlinedButton.icon(
                                onPressed: compose.submitting ? null : _pick,
                                icon: const Icon(Icons.photo_outlined),
                                label: const Text('Attach photo'),
                              ),
                            if (widget.pickAttachment != null)
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: <Widget>[
                                  OutlinedButton.icon(
                                    onPressed: compose.submitting
                                        ? null
                                        : () =>
                                              _pickP42(BoardPickSource.gallery),
                                    icon: const Icon(
                                      Icons.photo_library_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Photos'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: compose.submitting
                                        ? null
                                        : () =>
                                              _pickP42(BoardPickSource.camera),
                                    icon: const Icon(
                                      Icons.photo_camera_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Camera'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: compose.submitting
                                        ? null
                                        : () => _pickP42(BoardPickSource.video),
                                    icon: const Icon(
                                      Icons.videocam_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Video'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: compose.submitting
                                        ? null
                                        : () => _pickP42(
                                            BoardPickSource.document,
                                          ),
                                    icon: const Icon(
                                      Icons.attach_file,
                                      size: 18,
                                    ),
                                    label: const Text('File'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: compose.submitting
                                        ? null
                                        : _addLink,
                                    icon: const Icon(Icons.link, size: 18),
                                    label: const Text('Link'),
                                  ),
                                ],
                              ),
                            if (compose.isEditing)
                              ..._editAttachmentSection(compose)
                            else if (widget.pickAttachment != null &&
                                compose.attachments.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              for (
                                int i = 0;
                                i < compose.attachments.length;
                                i++
                              )
                                _AttachmentDraftTile(
                                  key: ValueKey<String>(
                                    compose.attachments[i].key,
                                  ),
                                  item: compose.attachments[i],
                                  index: i,
                                  total: compose.attachments.length,
                                  enabled: !compose.submitting,
                                  onRemove: () => compose.removeAttachmentAt(i),
                                  onUp: i == 0
                                      ? null
                                      : () => compose.moveAttachment(i, i - 1),
                                  onDown: i == compose.attachments.length - 1
                                      ? null
                                      : () => compose.moveAttachment(i, i + 1),
                                ),
                              const SizedBox(height: 4),
                              Text(
                                '${compose.attachments.length} of '
                                '$postAttachmentMaxPerPost attachments',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Color(0xFF5B6B73),
                                ),
                              ),
                            ],
                            if (!compose.isEditing &&
                                compose.media.hasBytes) ...[
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  const Icon(
                                    Icons.image_outlined,
                                    color: Color(0xFF0E5A66),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Photo attached · '
                                      '${_sizeLabel(compose.media.bytes!.length)}'
                                      ' · ${_uploadLabel(compose.media.state)}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Remove photo',
                                    onPressed: compose.submitting
                                        ? null
                                        : compose.clearImage,
                                    icon: const Icon(Icons.close),
                                  ),
                                ],
                              ),
                            ],
                            if ((compose.editError ?? compose.errorMessage) !=
                                null) ...[
                              const SizedBox(height: 8),
                              Text(
                                compose.editError ?? compose.errorMessage!,
                                style: const TextStyle(
                                  color: Color(0xFFE5484D),
                                  fontSize: 13,
                                ),
                              ),
                            ],
                            if (compose.editWarning != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                compose.editWarning!,
                                style: const TextStyle(
                                  color: Color(0xFF5B6B73),
                                  fontSize: 13,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF0E5A66),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                              ),
                              onPressed: canPublish ? _submit : null,
                              child: compose.submitting || compose.savingEdit
                                  ? const SizedBox(
                                      height: 20,
                                      width: 20,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(
                                      compose.isEditing
                                          ? 'Save changes'
                                          : compose.createdPost != null
                                          ? 'Retry attachments'
                                          : 'Post',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                            ),
                            // Disabled buttons need a reason: say what is
                            // missing instead of leaving the user tapping a
                            // grey control.
                            if (!canPublish &&
                                !compose.submitting &&
                                !compose.savingEdit &&
                                !compose.isEditing &&
                                compose.createdPost == null &&
                                !widget.canSubmit) ...[
                              const SizedBox(height: 8),
                              const Text(
                                'Sign in to publish this post.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF5B6B73),
                                ),
                              ),
                            ] else if (!canPublish &&
                                !compose.submitting &&
                                !compose.savingEdit &&
                                !compose.isEditing &&
                                compose.createdPost == null &&
                                compose.body.trim().isEmpty) ...[
                              const SizedBox(height: 8),
                              const Text(
                                'Write something or add a photo to post.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF5B6B73),
                                ),
                              ),
                            ],
                            if (!compose.isEditing && compose.hasOrphan) ...[
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFFE5484D),
                                ),
                                onPressed: () => compose.cleanupOrphan(
                                  deletePost: widget.deletePost,
                                  deleteObject: widget.deleteObject,
                                ),
                                icon: const Icon(Icons.delete_outline),
                                label: const Text(
                                  'Delete post (upload failed)',
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// One draft attachment row in the composer (P42).
///
/// Shows the filename/type/size, the honest upload state, remove and simple
/// move up/down controls. Nothing here uploads: the state object owns the
/// lifecycle and only reports "Uploaded" after the Storage upload and the
/// `post_attachments` insert both succeeded.
class _AttachmentDraftTile extends StatelessWidget {
  final ComposeAttachment item;
  final int index;
  final int total;
  final bool enabled;
  final VoidCallback onRemove;
  final VoidCallback? onUp;
  final VoidCallback? onDown;

  const _AttachmentDraftTile({
    super.key,
    required this.item,
    required this.index,
    required this.total,
    required this.enabled,
    required this.onRemove,
    this.onUp,
    this.onDown,
  });

  IconData get _icon {
    if (item.isLink) {
      return externalVideoProviderFor(item.externalUrl) != null
          ? Icons.smart_display_outlined
          : Icons.link;
    }
    switch (item.kind) {
      case PostAttachmentKind.image:
        return Icons.image_outlined;
      case PostAttachmentKind.video:
        return Icons.videocam_outlined;
      case PostAttachmentKind.file:
        return item.mimeType == 'application/pdf'
            ? Icons.picture_as_pdf_outlined
            : Icons.insert_drive_file_outlined;
      case PostAttachmentKind.link:
        return Icons.link;
    }
  }

  Color get _statusColor {
    switch (item.state) {
      case UploadState.failed:
        return const Color(0xFFE5484D);
      case UploadState.uploaded:
        return const Color(0xFF0E5A66);
      case UploadState.uploading:
      case UploadState.local:
        return const Color(0xFF5B6B73);
    }
  }

  @override
  Widget build(BuildContext context) {
    final String subtitle = <String>[
      item.statusLabel,
      if (!item.isLink && item.sizeBytes > 0)
        formatAttachmentSize(item.sizeBytes),
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F7F9),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE1E8ED)),
      ),
      child: Row(
        children: <Widget>[
          Icon(_icon, size: 18, color: const Color(0xFF0E5A66)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: _statusColor),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Move up',
            visualDensity: VisualDensity.compact,
            onPressed: enabled ? onUp : null,
            icon: const Icon(Icons.arrow_upward, size: 16),
          ),
          IconButton(
            tooltip: 'Move down',
            visualDensity: VisualDensity.compact,
            onPressed: enabled ? onDown : null,
            icon: const Icon(Icons.arrow_downward, size: 16),
          ),
          IconButton(
            tooltip: 'Remove',
            visualDensity: VisualDensity.compact,
            onPressed: enabled ? onRemove : null,
            icon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }
}

/// One edit-session attachment row (P43).
///
/// Published rows read as `Published`; newly picked items show their honest
/// upload state. Remove and move up/down controls edit the draft only — the
/// save call performs the row/object/position writes.
class _EditAttachmentTile extends StatelessWidget {
  final EditAttachmentSlot slot;
  final bool enabled;
  final VoidCallback onRemove;
  final VoidCallback? onUp;
  final VoidCallback? onDown;

  const _EditAttachmentTile({
    super.key,
    required this.slot,
    required this.enabled,
    required this.onRemove,
    this.onUp,
    this.onDown,
  });

  IconData get _icon {
    final PostAttachment? row = slot.published;
    if (row != null) {
      switch (row.kind) {
        case PostAttachmentKind.image:
          return Icons.image_outlined;
        case PostAttachmentKind.video:
          return Icons.videocam_outlined;
        case PostAttachmentKind.file:
          return row.mimeType == 'application/pdf'
              ? Icons.picture_as_pdf_outlined
              : Icons.insert_drive_file_outlined;
        case PostAttachmentKind.link:
          return externalVideoProviderFor(row.externalUrl) != null
              ? Icons.smart_display_outlined
              : Icons.link;
      }
    }
    final ComposeAttachment draft = slot.draft!;
    if (draft.isLink) return Icons.link;
    switch (draft.kind) {
      case PostAttachmentKind.image:
        return Icons.image_outlined;
      case PostAttachmentKind.video:
        return Icons.videocam_outlined;
      case PostAttachmentKind.file:
        return draft.mimeType == 'application/pdf'
            ? Icons.picture_as_pdf_outlined
            : Icons.insert_drive_file_outlined;
      case PostAttachmentKind.link:
        return Icons.link;
    }
  }

  /// Honest status line: published rows, then the local upload lifecycle.
  String get _status {
    if (slot.isPublished) return 'Published';
    final ComposeAttachment draft = slot.draft!;
    if (draft.isLink) return 'New link';
    switch (draft.state) {
      case UploadState.local:
        return 'New — ready to upload';
      case UploadState.uploading:
        return 'Uploading…';
      case UploadState.uploaded:
        return 'Uploaded';
      case UploadState.failed:
        return 'Upload failed';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F7F9),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE1E8ED)),
      ),
      child: Row(
        children: <Widget>[
          Icon(_icon, size: 18, color: const Color(0xFF0E5A66)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  slot.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  _status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: slot.isPublished
                        ? const Color(0xFF0E5A66)
                        : const Color(0xFF5B6B73),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Move up',
            visualDensity: VisualDensity.compact,
            onPressed: enabled ? onUp : null,
            icon: const Icon(Icons.arrow_upward, size: 16),
          ),
          IconButton(
            tooltip: 'Move down',
            visualDensity: VisualDensity.compact,
            onPressed: enabled ? onDown : null,
            icon: const Icon(Icons.arrow_downward, size: 16),
          ),
          IconButton(
            tooltip: 'Remove attachment',
            visualDensity: VisualDensity.compact,
            onPressed: enabled ? onRemove : null,
            icon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }
}
