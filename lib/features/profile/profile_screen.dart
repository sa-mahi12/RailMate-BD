/// F03 — minimal genuine profile screen (RailMate BD).
///
/// Reads the signed-in account from the passed [AuthState] (restored once in
/// `main.dart`); no new backend client, no fake data. Shows the account
/// email, display name/username from [AuthUser], email-verification state, a
/// Sign out button (`AuthState.signOut`) and a link to the AI key setup
/// route ([AppRoutes.keySetup]).
///
/// Tab insertion is F16 (coordinator-owned `home_shell.dart`); this file only
/// exposes the constructor below so the coordinator can plug it in.
library;

import 'package:flutter/material.dart';

import '../../app/routes.dart';
import '../../design/design.dart';
import '../../design/state/state.dart';
import '../auth/auth_state.dart';
import '../auth/auth_theme.dart';
import '../auth/telegram/telegram_verification_state.dart';
import '../auth/telegram/telegram_verify_section.dart';
import '../project/requirements_entry_card.dart';

/// Renders only the last four digits of a phone number.
///
/// The full number is never drawn: a demo can be projected, screenshotted or
/// recorded, and the app already masks key material elsewhere for the same
/// reason. `+8801712345678` becomes `+•••• 5678`.
String maskPhone(String raw) {
  final String digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length < 5) return '••••';
  final String last4 = digits.substring(digits.length - 4);
  return raw.trimLeft().startsWith('+') ? '+•••• $last4' : '•••• $last4';
}

/// Signed-in account profile driven by the shared session state.
class ProfileScreen extends StatelessWidget {
  /// Shared session state (restored once at startup in `main.dart`).
  final AuthState auth;

  /// P41 Telegram phone verification; null hides the section (tests that do
  /// not exercise it).
  final TelegramVerificationState? telegram;

  /// P43 safety entries. Each is shown only when the host supplied the
  /// callback, so a preview or test build never shows a dead control.
  final VoidCallback? onOpenMyReports;
  final VoidCallback? onOpenBlockedUsers;
  final VoidCallback? onOpenModeration;

  /// P44: staff role administration (ADMIN only; the server re-checks).
  final VoidCallback? onOpenStaffAdmin;

  /// P43: posts this account hid for itself (reversible, author never told).
  final VoidCallback? onOpenHiddenPosts;

  /// Teacher-facing checklist. Shown for signed-in and signed-out visitors so
  /// a demo never depends on having credentials.
  final VoidCallback? onOpenCourseGuide;

  /// Opens sign-in from the signed-out profile; null in previews/tests.
  final VoidCallback? onSignIn;

  /// Route name for guard-friendly navigation (wired by F16).
  static const String routeName = '/profile';

  const ProfileScreen({
    super.key,
    required this.auth,
    this.telegram,
    this.onOpenMyReports,
    this.onOpenBlockedUsers,
    this.onOpenModeration,
    this.onOpenStaffAdmin,
    this.onOpenHiddenPosts,
    this.onOpenCourseGuide,
    this.onSignIn,
  });

  void _openKeySetup(BuildContext context) {
    Navigator.of(context).pushNamed(AppRoutes.keySetup);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kAuthPageBg,
      appBar: AppBar(
        backgroundColor: kAuthTeal,
        foregroundColor: Colors.white,
        title: const Text('Profile'),
      ),
      body: ListenableBuilder(
        listenable: auth,
        builder: (BuildContext context, _) {
          final user = auth.user;
          if (user == null) {
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: <Widget>[
                    EmptyState(
                      icon: Icons.account_circle_outlined,
                      title: 'Not signed in',
                      message: 'Sign in to see your profile.',
                      actionLabel: onSignIn == null ? null : 'Sign in',
                      onAction: onSignIn,
                    ),
                    if (onOpenCourseGuide != null) ...<Widget>[
                      const SizedBox(height: 16),
                      CourseRequirementsEntryCard(
                        onTap: onOpenCourseGuide!,
                        compact: true,
                      ),
                    ],
                  ],
                ),
              ),
            );
          }

          final String? fullName = user.fullName?.trim();
          final String? username = user.username?.trim();
          final String displayName = (fullName != null && fullName.isNotEmpty)
              ? fullName
              : (username != null && username.isNotEmpty)
              ? '@$username'
              : user.email.isNotEmpty
              ? user.email
              : (user.phone ?? 'Account');
          final bool busy = auth.isBusy;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                FadeSlideIn(
                  child: AuthSheet(
                    child: Column(
                      children: <Widget>[
                        CircleAvatar(
                          radius: 28,
                          backgroundColor: kAuthTeal,
                          child: Text(
                            displayName.isNotEmpty
                                ? displayName[0].toUpperCase()
                                : '?',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          displayName,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        if (user.email.isNotEmpty &&
                            user.email != displayName) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            user.email,
                            style: const TextStyle(color: kAuthHint),
                            textAlign: TextAlign.center,
                          ),
                        ],
                        const SizedBox(height: 8),
                        // Keyed by the verification verdict so switching to
                        // "verified" cross-fades the badge.
                        AnimatedSwap(
                          child: Text(
                            user.emailConfirmed
                                ? 'Email verified'
                                : 'Email not verified yet',
                            key: ValueKey<bool>(user.emailConfirmed),
                            style: TextStyle(
                              color: user.emailConfirmed
                                  ? kAuthGreen
                                  : kAuthDanger,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if ((username != null && username.isNotEmpty) ||
                    (user.phone != null && user.phone!.isNotEmpty))
                  FadeSlideIn(
                    delay: const Duration(milliseconds: 60),
                    child: AuthSheet(
                      child: Column(
                        children: <Widget>[
                          if (username != null && username.isNotEmpty)
                            _ProfileRow(label: 'Username', value: '@$username'),
                          if (user.phone != null && user.phone!.isNotEmpty)
                            _ProfileRow(
                              label: 'Phone',
                              value: maskPhone(user.phone!),
                            ),
                          // Consumer gate: the raw Account ID (a database UUID) meant nothing to a
                          // passenger, so the row was removed. Support flows use
                          // the email/username above; nothing else needs the id.
                        ],
                      ),
                    ),
                  ),
                if (telegram != null) ...<Widget>[
                  const SizedBox(height: 12),
                  TelegramVerifySection(state: telegram!),
                ],
                if (auth.status == AuthStatus.needsVerification) ...<Widget>[
                  const Text(
                    'Check your inbox for the confirmation email to unlock '
                    'account features.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kAuthHint, fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                ],
                if (auth.status == AuthStatus.error &&
                    auth.errorMessage.isNotEmpty) ...<Widget>[
                  Text(
                    auth.errorMessage,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: kAuthDanger),
                  ),
                  const SizedBox(height: 12),
                ],
                if (onOpenMyReports != null ||
                    onOpenBlockedUsers != null ||
                    onOpenHiddenPosts != null ||
                    onOpenModeration != null ||
                    onOpenStaffAdmin != null ||
                    onOpenCourseGuide != null) ...<Widget>[
                  AuthSheet(
                    child: Column(
                      children: <Widget>[
                        if (onOpenCourseGuide != null)
                          _SafetyRow(
                            icon: Icons.checklist_rtl,
                            label: 'Course requirements (demo guide)',
                            onTap: onOpenCourseGuide!,
                          ),
                        if (onOpenMyReports != null)
                          _SafetyRow(
                            icon: Icons.flag_outlined,
                            label: 'My reports',
                            onTap: onOpenMyReports!,
                          ),
                        if (onOpenBlockedUsers != null)
                          _SafetyRow(
                            icon: Icons.block_outlined,
                            label: 'Blocked accounts',
                            onTap: onOpenBlockedUsers!,
                          ),
                        if (onOpenHiddenPosts != null)
                          _SafetyRow(
                            icon: Icons.visibility_off_outlined,
                            label: 'Hidden posts',
                            onTap: onOpenHiddenPosts!,
                          ),
                        if (onOpenModeration != null)
                          _SafetyRow(
                            icon: Icons.shield_outlined,
                            label: 'Moderation',
                            onTap: onOpenModeration!,
                          ),
                        if (onOpenStaffAdmin != null)
                          _SafetyRow(
                            icon: Icons.admin_panel_settings_outlined,
                            label: 'Staff & roles',
                            onTap: onOpenStaffAdmin!,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                AnimatedSwap(
                  child: AuthPrimaryButton(
                    key: ValueKey<bool>(busy),
                    label: 'Sign out',
                    loading: busy,
                    onPressed: busy
                        ? null
                        : () {
                            auth.signOut();
                          },
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : () => _openKeySetup(context),
                    icon: const Icon(
                      Icons.auto_awesome_outlined,
                      color: kAuthTeal,
                    ),
                    // Consumer gate: "AI key setup" names the mechanism, not
                    // the benefit. The feature is an optional writing helper
                    // for board posts; the key mechanics live inside that
                    // screen, explained there.
                    label: const Text(
                      'AI writing help',
                      style: TextStyle(color: kAuthTeal),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: kAuthTeal),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                FadeSlideIn(
                  delay: const Duration(milliseconds: 120),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 20),
                    child: TextButton.icon(
                      onPressed: () => showAboutDialog(
                        context: context,
                        applicationName: 'RailMate BD',
                        applicationVersion: '1.0.0',
                        applicationLegalese:
                            'DEMONSTRATION ONLY. Timetables, fares and '
                            'bookings in this app are a class project '
                            'simulation: no real money moves and no ticket '
                            'shown here is valid for travel.',
                        children: const <Widget>[
                          SizedBox(height: 12),
                          Text(
                            'RailMate BD plans demo train journeys, keeps '
                            'your bookings and tickets, hosts a traveller '
                            'board, and can polish a board post draft with '
                            'an optional AI helper that only ever uses a '
                            'key you enter yourself.',
                          ),
                        ],
                      ),
                      icon: const Icon(Icons.info_outline, color: kAuthHint),
                      label: const Text(
                        'About this app',
                        style: TextStyle(color: kAuthHint),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Label/value row for genuine account fields (never fake data).
class _ProfileRow extends StatelessWidget {
  final String label;
  final String value;

  const _ProfileRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(color: kAuthHint, fontSize: 13),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// P43 - one safety entry row. Plain row + InkWell so it stays safe inside the
/// white AuthSheet (no ListTile-in-DecoratedBox assertion) and keeps a 48 px
/// tap target with semantics.
class _SafetyRow extends StatelessWidget {
  const _SafetyRow({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Row(
            children: <Widget>[
              Icon(icon, size: 20, color: kAuthTeal),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(fontSize: 14, color: kAuthTeal),
                ),
              ),
              const Icon(Icons.chevron_right, size: 18, color: kAuthHint),
            ],
          ),
        ),
      ),
    );
  }
}
