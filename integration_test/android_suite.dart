import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'gigaam_microphone_test.dart' as recognition;
import 'office_suite.dart' as office;

// Keep one driver connection for the entire offline run. Exercise the camera
// before switching Flutter's rendering surface for editor screenshots.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('offline_recognition', recognition.main);
  office.main();
}
