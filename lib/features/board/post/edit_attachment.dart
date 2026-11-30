/// P43 — one attachment slot in the edit composer.
///
/// An edit can mix already-published rows (loaded from `post_attachments`)
/// with newly picked files/links. The slot keeps that distinction so the
/// state layer knows which rows must be deleted, which must be uploaded, and
/// which already have an id for the reorder RPC.
library;

import '../media/post_attachment.dart';
import 'compose_attachment.dart';

/// One row of the edit composer: a published attachment or a new draft pick.
class EditAttachmentSlot {
  /// Published `post_attachments` row (null for a new pick).
  final PostAttachment? published;

  /// Newly picked file/link (null for a published row).
  final ComposeAttachment? draft;

  /// A slot backed by an already-persisted attachment row.
  const EditAttachmentSlot.published(PostAttachment this.published)
    : draft = null;

  /// A slot backed by a file/link picked in this edit session.
  const EditAttachmentSlot.draft(ComposeAttachment this.draft)
    : published = null;

  /// True when this slot already has a `post_attachments` row.
  bool get isPublished => published != null;

  /// True when this slot still needs an upload + row insert.
  bool get isDraft => draft != null;

  /// Stable list key (published row id, else the draft's local key).
  String get key {
    final PostAttachment? row = published;
    if (row != null) {
      return 'saved-${row.id ?? row.storagePath ?? row.externalUrl}';
    }
    return draft!.key;
  }

  /// Attachment kind used by the composer icon.
  PostAttachmentKind get kind => published?.kind ?? draft!.kind;

  /// Human label: original filename, link label or path tail.
  String get label => published?.fileName ?? draft!.filename;

  /// Storage object path for an uploaded file, or null for links/drafts that
  /// have not been uploaded yet.
  String? get storagePath => published?.storagePath ?? draft?.remotePath;

  /// Persisted row id, or null while the slot is still a local draft.
  String? get attachmentId => published?.id ?? draft?.attachmentId;
}
