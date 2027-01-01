final _floorPattern = RegExp(r'(-?\d+)\s*(?:F|階)', caseSensitive: false);
final _basementPattern = RegExp(
  r'(?:B|地下)\s*(\d+)\s*(?:F|階)?',
  caseSensitive: false,
);

String _normalizeFloorText(String input) {
  return input
      .trim()
      // Full-width ASCII, such as 「Ｂ１Ｆ」, sits 0xFEE0 above the plain one.
      .replaceAllMapped(
        RegExp('[！-～]'),
        (match) => String.fromCharCode(match[0]!.codeUnitAt(0) - 0xFEE0),
      )
      .replaceAll(RegExp('[ー−]'), '-')
      .replaceAll('　', ' ');
}

int? parseFloorNumber(String input) {
  final value = _normalizeFloorText(input);
  if (value.isEmpty) {
    return null;
  }

  // Every parse is a tryParse: an unusual label must yield null rather than
  // throwing out of whatever is rendering the place.
  final basement = _basementPattern.firstMatch(value);
  if (basement != null) {
    final parsed = int.tryParse(basement.group(1) ?? '');
    if (parsed != null) {
      return -parsed;
    }
  }

  final floor = _floorPattern.firstMatch(value);
  if (floor != null) {
    final parsed = int.tryParse(floor.group(1) ?? '');
    if (parsed != null) {
      return parsed;
    }
  }

  return int.tryParse(value);
}
