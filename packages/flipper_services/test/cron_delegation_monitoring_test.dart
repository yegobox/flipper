import 'package:flipper_services/cron_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('nothing is running yet: disposing is harmless', () {
    CronService().dispose();
  });
}
