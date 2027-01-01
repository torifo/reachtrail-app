import 'package:flutter_test/flutter_test.dart';
import 'package:reachtrail_app/utils/local_id.dart';

// Also run with `flutter test --platform chrome test/local_id_test.dart`:
// the web build is where this used to throw, so nothing could be saved.
void main() {
  test('builds a different id each time', () {
    final ids = {for (var i = 0; i < 1000; i++) newLocalId()};
    expect(ids, hasLength(1000));
  });
}
