import 'package:clock/clock.dart';

/// The time for a change made on top of the version from [version] by the app
/// itself, such as clearing a split.
///
/// Only just later: other devices take it over, but anything the user changed
/// after that version, and that hasn't arrived yet, still counts as newer.
DateTime justAfter(DateTime version) =>
    version.add(const Duration(milliseconds: 1));

/// [justAfter] the version in a subscription's document.
DateTime justAfterDoc(Map<String, dynamic> data) {
  for (final key in const ['updatedAt', 'createdAt']) {
    final value = data[key];
    final time = value is String ? DateTime.tryParse(value) : null;
    if (time != null) return justAfter(time);
  }
  return DateTime.now();
}

/// [justAfterDoc] as the document has its times. Versions before 1.1.0 write
/// theirs without a time zone, and would take the same moment in UTC for an
/// earlier or later one than their own.
String justAfterInDoc(Map<String, dynamic> data) {
  final time = justAfterDoc(data);
  final written = data['updatedAt'] ?? data['createdAt'];
  final withoutZone =
      written is String && DateTime.tryParse(written)?.isUtc == false;
  return (withoutZone ? time : time.toUtc()).toIso8601String();
}

/// The time for something the user does now ([now], if they did it a moment
/// ago), on top of what they did at [previous].
///
/// That can lie ahead, when the clock was wrong. What is done now still has to
/// count as later, also later than changes the app made [justAfter].
DateTime userTime({DateTime? previous, DateTime? now}) {
  final time = now ?? clock.now();
  final earliest = previous?.add(const Duration(seconds: 1));
  return earliest == null || time.isAfter(earliest) ? time : earliest;
}
