/// P43 — block / unblock control for a public profile.
///
/// Semantics, exactly as the database applies them: a block is one-way and
/// silent. The blocked account cannot open *your* profile card, read your
/// posts or comments or attachments, or comment on your posts. Their own
/// public content stays visible to you — a block is not a mutual hide.
///
/// The caller injects the service, so this widget can be dropped onto the
/// existing public profile screen without that screen constructing a backend
/// client.
library;

import 'package:flutter/material.dart';

import '../../../design/design.dart';
import '../moderation_service.dart';

/// Block/unblock bar for one other account.
class ProfileSafetyBar extends StatefulWidget {
  /// Injected service.
  final ModerationService service;

  /// Account whose profile is open.
  final String targetUserId;

  /// Signed-in account; null hides the control entirely.
  final String? currentUserId;

  /// Public label used in the confirmation copy.
  final String? targetLabel;

  const ProfileSafetyBar({
    super.key,
    required this.service,
    required this.targetUserId,
    required this.currentUserId,
    this.targetLabel,
  });

  @override
  State<ProfileSafetyBar> createState() => _ProfileSafetyBarState();
}

class _ProfileSafetyBarState extends State<ProfileSafetyBar> {
  bool _blocked = false;
  bool _known = false;
  bool _busy = false;
  String? _error;

  /// A signed-out reader and your own profile get no control.
  bool get _wired =>
      widget.currentUserId != null &&
      widget.currentUserId!.isNotEmpty &&
      widget.currentUserId != widget.targetUserId;

  @override
  void initState() {
    super.initState();
    if (_wired) _load();
  }

  Future<void> _load() async {
    try {
      final List<BlockedUser> blocks = await widget.service.myBlocks();
      if (!mounted) return;
      setState(() {
        _blocked = blocks.any(
          (BlockedUser b) => b.userId == widget.targetUserId,
        );
        _known = true;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = "Couldn't check your block list.";
      });
    }
  }

  Future<void> _block() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Block this traveller?'),
        content: Text(
          'They will no longer be able to open your profile card, read your '
          'posts or comments or attachments, or comment on your posts. '
          'Their public content stays visible to you. They are not told '
          'about the block.${_labelSuffix()}',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Block this traveller'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _apply(block: true);
  }

  Future<void> _unblock() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Unblock this traveller?'),
        content: const Text(
          'They can reach your public profile and comment on your posts '
          'again. Their own content is unchanged.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Unblock'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _apply(block: false);
  }

  String _labelSuffix() {
    final String? label = widget.targetLabel;
    if (label == null || label.trim().isEmpty) return '';
    return '\n\nYou are blocking $label.';
  }

  Future<void> _apply({required bool block}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (block) {
        await widget.service.blockUser(widget.targetUserId);
      } else {
        await widget.service.unblockUser(widget.targetUserId);
      }
      if (!mounted) return;
      setState(() {
        _blocked = block;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ModerationException
            ? error.message
            : "Couldn't update the block. Try again.";
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_wired) return const SizedBox.shrink();
    final String? error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        OutlinedButton.icon(
          onPressed: (_busy || !_known) ? null : (_blocked ? _unblock : _block),
          icon: Icon(_blocked ? Icons.person_add_alt : Icons.block, size: 18),
          label: Text(
            _busy
                ? 'Working…'
                : _blocked
                ? 'Unblock'
                : 'Block',
          ),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  error,
                  style: const TextStyle(fontSize: 12, color: AppColors.danger),
                ),
                if (!_known)
                  TextButton(onPressed: _load, child: const Text('Retry')),
              ],
            ),
          ),
      ],
    );
  }
}
