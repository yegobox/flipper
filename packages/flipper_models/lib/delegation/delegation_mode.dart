import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:supabase_models/brick/repository/storage.dart';

/// Where this computer's receipts are signed and printed. Chosen per computer
/// in settings; it never changes by itself.
enum DelegationMode {
  /// This computer signs and prints.
  printHere,

  /// This computer cannot reach the EBM server: another one signs and prints.
  signAndPrint,

  /// This computer signs, but has no printer: another one only prints.
  printOnly;

  static const _key = 'delegationMode';

  /// The switch from before there were two jobs. Still written, because
  /// signing and the menu read it: on means "another computer signs".
  static const _switchKey = 'enableTransactionDelegation';

  static DelegationMode of(LocalStorage box) {
    // Nothing leaves this device in local mode, so no other one can print.
    if (LocalMode.isOn) return printHere;
    final switchedOn = box.readBool(key: _switchKey) ?? false;
    if (switchedOn) return signAndPrint;
    // The switch decides about signing, so a leftover choice cannot.
    return box.readString(key: _key) == printOnly.name ? printOnly : printHere;
  }

  Future<void> save(LocalStorage box) async {
    await box.writeString(key: _key, value: name);
    await box.writeBool(key: _switchKey, value: this == signAndPrint);
  }
}
