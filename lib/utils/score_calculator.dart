import '../models/dine_challenge_record.dart';

const int currentScoreVersion = 3;

/// Japanese floors run …B2, B1, 1F, 2F…: there is no floor 0, so a basement
/// moves up by one before floors are subtracted.
int _floorIndex(int floorNumber) =>
    floorNumber < 0 ? floorNumber + 1 : floorNumber;

int calculateVerticalFloorTravel({
  required int? startFloorNumber,
  required int? entryFloorNumber,
  required int? destinationFloorNumber,
}) {
  final normalizedEntry =
      entryFloorNumber ?? startFloorNumber ?? destinationFloorNumber;
  return (startFloorNumber != null && normalizedEntry != null
          ? (_floorIndex(startFloorNumber) - _floorIndex(normalizedEntry)).abs()
          : 0) +
      (destinationFloorNumber != null && normalizedEntry != null
          ? (_floorIndex(destinationFloorNumber) - _floorIndex(normalizedEntry))
                .abs()
          : 0);
}

double calculateDifficultyScore({
  required double routeDistanceMeters,
  required int baseVerticalFloors,
  required int placeVerticalFloors,
  required bool baseHasElevator,
  required bool placeHasElevator,
  required DineType dineType,
}) {
  const stairFloorWeight = 28.0;
  const elevatorFloorWeight = 10.0;
  const dineInBonus = 120.0;
  const takeoutBonus = 35.0;
  final baseFloorScore =
      baseVerticalFloors *
      (baseHasElevator ? elevatorFloorWeight : stairFloorWeight);
  final placeFloorScore =
      placeVerticalFloors *
      (placeHasElevator ? elevatorFloorWeight : stairFloorWeight);
  final dineScore = switch (dineType) {
    DineType.dineIn => dineInBonus,
    DineType.takeout => takeoutBonus,
  };
  return routeDistanceMeters + baseFloorScore + placeFloorScore + dineScore;
}
