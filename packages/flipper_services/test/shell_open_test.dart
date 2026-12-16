import 'dart:io';

import 'package:flipper_services/shell_open/shell_open.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'off Windows there is no shell to ask, so the caller falls back',
    () async {
      expect(await shellOpenFile('/tmp/receipt.pdf'), isFalse);
    },
    skip: Platform.isWindows ? 'ShellExecuteW would open a viewer' : false,
  );
}
