/// Date-only calendar helpers for the Davao del Sur chapter.
const Duration _manilaUtcOffset = Duration(hours: 8);

/// Returns the current calendar date in the Philippines (Asia/Manila).
///
/// Accepting [instant] keeps date-boundary behavior deterministic in tests.
DateTime manilaToday([DateTime? instant]) {
  final manila = (instant ?? DateTime.now()).toUtc().add(_manilaUtcOffset);
  return DateTime(manila.year, manila.month, manila.day);
}

/// Whether a date-only value falls before today's Manila calendar date.
bool isBeforeManilaToday(DateTime value, {DateTime? now}) {
  final calendarDate = DateTime(value.year, value.month, value.day);
  return calendarDate.isBefore(manilaToday(now));
}
