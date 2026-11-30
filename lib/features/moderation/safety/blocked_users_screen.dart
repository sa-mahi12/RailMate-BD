/// P43 — the signed-in account's block list.
///
/// Only the outbound list exists on the client: the server never discloses who
/// blocked you, so this screen can never be used to discover that somebody
/// did. Unblocking is immediate and is the only action here.
library;

import 'package:flutter/material.dart';

import '../../../design/design.dart';
import '../../../design/state/state.dart';
import '../moderation_format.dart';
import '../moderation_service.dart';

/// List of accounts this account has blocked.
class BlockedUsersScreen extends StatefulWidget {
  /// Injected service.
  final ModerationService service;

  const BlockedUsersScreen({super.key, required this.service});

  @override
  State<BlockedUsersScreen> createState() => _BlockedUsersScreenState();
}

class _BlockedUsersScreenState extends State<BlockedUsersScreen> {
  List<BlockedUser>? _blocks;
  String? _error;
  bool _loading = true;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<BlockedUser> blocks = await widget.service.myBlocks();
      if (!mounted) return;
      setState(() {
        _blocks = blocks;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ModerationException
            ? error.message
            : "Couldn't load your blocked accounts. Try again.";
        _loading = false;
      });
    }
  }

  Future<void> _unblock(BlockedUser user) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Unblock this traveller?'),
        content: Text(
          '${user.label} can reach your public profile and comment on your '
          'posts again.',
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

    setState(() => _busyId = user.userId);
    try {
      await widget.service.unblockUser(user.userId);
      if (!mounted) return;
      setState(() {
        _blocks = <BlockedUser>[
          for (final BlockedUser row in _blocks ?? const <BlockedUser>[])
            if (row.userId != user.userId) row,
        ];
        _busyId = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ModerationException
            ? error.message
            : "Couldn't unblock that account. Try again.";
        _busyId = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.pageBackground,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.onPrimary,
        title: const Text('Blocked accounts'),
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.page),
        child: SkeletonList(
          itemCount: 3,
          semanticsLabel: 'Loading blocked accounts',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    if (error != null && (_blocks == null || _blocks!.isEmpty)) {
      return ErrorState(
        title: "Couldn't load blocked accounts",
        message: error,
        onRetry: _load,
      );
    }
    final List<BlockedUser> blocks = _blocks ?? const <BlockedUser>[];
    if (blocks.isEmpty) {
      return const EmptyState(
        title: 'No blocked accounts',
        message:
            'Blocking a traveller hides your public profile and posts '
            'from them, and stops them commenting on your posts.',
        icon: Icons.block,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.page),
        children: <Widget>[
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s8),
              child: Text(
                error,
                style: const TextStyle(fontSize: 12, color: AppColors.danger),
              ),
            ),
          for (final BlockedUser user in blocks)
            Container(
              margin: const EdgeInsets.only(bottom: AppSpacing.s8),
              padding: const EdgeInsets.all(AppSpacing.s12),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: AppRadii.cardRadius,
              ),
              child: Row(
                children: <Widget>[
                  const CircleAvatar(
                    radius: 18,
                    backgroundColor: AppColors.primary,
                    child: Icon(
                      Icons.person_outline,
                      size: 18,
                      color: AppColors.onPrimary,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          user.label,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'Blocked ${moderationAge(user.blockedAt)}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: _busyId == user.userId
                        ? null
                        : () => _unblock(user),
                    child: Text(
                      _busyId == user.userId ? 'Working…' : 'Unblock',
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
