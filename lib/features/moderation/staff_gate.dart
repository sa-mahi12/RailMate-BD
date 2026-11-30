/// P43 — the console gate.
///
/// The gate answers exactly one question: is the signed-in account staff?
///
/// * Not staff (or signed out) → a neutral "Not available" card. It never
///   says "moderation", never names a panel and never offers a request-access
///   action, so a normal account cannot learn that a console exists.
/// * Transport failure → a generic retryable error. Still no hint.
/// * Staff → the builder, which receives the identity the server returned.
///
/// Capability checks inside the screens are separate: staff can see a screen
/// but an action the role cannot perform is disabled with the exact capability
/// it needs. The database re-checks every call regardless.
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';
import 'moderation_service.dart';

/// Builds the staff-only body once the gate has an identity.
typedef StaffGateBuilder = Widget Function(
  BuildContext context,
  StaffIdentity identity,
  ModerationService service,
);

/// Gate + scaffold for every console screen.
class StaffGate extends StatefulWidget {
  /// Service used to resolve the caller's identity (and handed to [builder]).
  final ModerationService service;

  /// App bar title shown to staff only.
  final String title;

  /// Staff-only body.
  final StaffGateBuilder builder;

  /// Extra app-bar actions for the staff body.
  final List<Widget> actions;

  const StaffGate({
    super.key,
    required this.service,
    required this.title,
    required this.builder,
    this.actions = const <Widget>[],
  });

  /// Neutral copy, shared so it cannot drift into a hint.
  static const String unavailableTitle = 'Not available';
  static const String unavailableMessage =
      'This page is not available for your account.';

  @override
  State<StaffGate> createState() => _StaffGateState();
}

class _StaffGateState extends State<StaffGate> {
  StaffIdentity? _identity;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final StaffIdentity identity = await widget.service.myIdentity();
      if (!mounted) return;
      setState(() {
        _identity = identity;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final StaffIdentity? identity = _identity;
    final bool staff = identity != null && identity.isStaff;
    return Scaffold(
      backgroundColor: AppColors.pageBackground,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.onPrimary,
        title: Text(staff ? widget.title : ''),
        actions: staff ? widget.actions : const <Widget>[],
      ),
      body: _body(identity),
    );
  }

  Widget _body(StaffIdentity? identity) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.page),
        child: SkeletonList(
          itemCount: 3,
          semanticsLabel: 'Loading',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    if (_failed) {
      return ErrorState(
        title: 'Not available right now',
        message:
            "We couldn't check this page. Check your connection and "
            'try again.',
        onRetry: _load,
      );
    }
    if (identity == null || !identity.isStaff) {
      return const EmptyState(
        title: StaffGate.unavailableTitle,
        message: StaffGate.unavailableMessage,
        icon: Icons.lock_outline,
      );
    }
    return widget.builder(context, identity, widget.service);
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
