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
