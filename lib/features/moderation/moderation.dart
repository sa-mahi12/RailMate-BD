/// P43 — moderation console and safety surfaces (barrel).
///
/// Everything a coordinator needs to wire the feature from `lib/app/`:
/// the service, the console screens, the safety widgets and the report sheet's
/// submission seam. Importing this file pulls in Flutter (the screens), so it
/// is meant for the app layer, not for pure-Dart tests of the models.
library;

export 'moderation_action_sheet.dart';
export 'moderation_audit_screen.dart';
export 'moderation_case_screen.dart';
export 'moderation_fakes.dart';
export 'moderation_format.dart';
export 'moderation_models.dart';
export 'moderation_notices.dart';
export 'moderation_overview_screen.dart';
export 'moderation_queue_screen.dart';
export 'moderation_service.dart';
export 'safety/blocked_users_screen.dart';
export 'safety/my_reports_screen.dart';
export 'safety/profile_safety_bar.dart';
export 'staff_gate.dart';
export 'visibility.dart';
