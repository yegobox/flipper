import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/branch_sms_config.model.dart';

/// OpenWA is retired: every branch sends WhatsApp through Meta Cloud API,
/// including rows that still hold the old OpenWA code (1).
void main() {
  test('a new config defaults to Meta', () {
    expect(
      BranchSmsConfig(branchId: 'b1').whatsappProvider,
      WhatsAppChannel.meta,
    );
  });

  test('every stored code is sent to data-connector as meta', () {
    for (final code in [null, 1, WhatsAppChannel.meta, 99]) {
      expect(WhatsAppChannel.toApiProvider(code), 'meta', reason: '$code');
    }
  });
}
