import 'dart:math' as math;

final _idRandom = math.Random();

/// Builds a locally unique id.
///
/// A bare timestamp is not enough: on the web `DateTime` is backed by JS `Date`
/// and only has millisecond resolution, so two saves in the same millisecond
/// would collide and one record would silently overwrite the other.
String newLocalId() {
  // Not `1 << 32`: on the web that is 0, and nextInt(0) throws.
  final random = _idRandom.nextInt(0x100000000).toRadixString(36);
  return '${DateTime.now().microsecondsSinceEpoch}-$random';
}
