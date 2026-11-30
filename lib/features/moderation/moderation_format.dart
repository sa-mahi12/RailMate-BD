/// P43 — small formatting helpers for the moderation surfaces.
///
/// Kept local (rather than importing the board's formatter) so this feature
/// owns no file outside `lib/features/moderation/` and stays independently
/// editable. Pure Dart.
library;

/// Age label for a moderation timestamp.
///
/// Buckets: `just now`, `Nm ago`, `Nh ago`, `Nd ago`, then the absolute
/// `D Mon yyyy` beyond a week. A future timestamp (server/device clock skew)
/// clamps to `just now` instead of printing a negative age. Empty for null.
String moderationAge(DateTime? at, {DateTime? now}) {
  if (at == null) return '';
  final Duration age = (now ?? DateTime.now()).difference(at);
  if (age.isNegative || age.inSeconds < 60) return 'just now';
  if (age.inMinutes < 60) return '${age.inMinutes}m ago';
  if (age.inHours < 24) return '${age.inHours}h ago';
  if (age.inDays < 7) return '${age.inDays}d ago';
  return _absolute(at);
}

/// Label for a *future* moderation deadline (`for 7d`, `until 2 Dec 2026`).
///
/// Used for a suspension expiry, where [moderationAge] would describe the
/// past. An already-expired deadline reads `expired`.
String moderationFuture(DateTime? at, {DateTime? now}) {
  if (at == null) return 'with no expiry';
  final Duration left = at.difference(now ?? DateTime.now());
  if (left.isNegative) return 'expired';
  if (left.inMinutes < 60) return 'for ${left.inMinutes}m';
  if (left.inHours < 24) return 'for ${left.inHours}h';
  if (left.inDays <= 7) return 'for ${left.inDays}d';
  return 'until ${_absolute(at)}';
}

/// Short, opaque reference for a UUID (`a1b2c3d4`).
///
/// Case ids and target ids are uuids; eight characters are enough to tell two
/// rows apart without pretending to be a human ticket number.
String shortRef(String id) {
  final String trimmed = id.trim();
  if (trimmed.isEmpty) return 'unknown';
  return trimmed.length > 8 ? trimmed.substring(0, 8) : trimmed;
}

String _absolute(DateTime at) {
  const List<String> months = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final DateTime local = at.toLocal();
  final int index = local.month - 1;
  final String month = (index >= 0 && index < months.length)
      ? months[index]
      : '${local.month}';
  return '${local.day} $month ${local.year}';
}
