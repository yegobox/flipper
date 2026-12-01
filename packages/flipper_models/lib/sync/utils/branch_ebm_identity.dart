import 'package:supabase_models/brick/models/all_models.dart';

/// Stamps [variant] with the TIN and branch ID (`bhfId`) of the branch's EBM
/// before it goes to RRA, replacing whatever it carried. The VSDC signs items
/// only for the device initialized under that TIN and branch ID; anything else
/// is "900 Missing Header Information". The device-level `bhfId` cached in
/// local storage starts as "00" at login and is only corrected by a sale or
/// System Configuration, so a variant built from it can carry the wrong one.
/// Returns true when anything changed.
bool applyBranchEbmIdentity(Variant variant, Ebm ebm) {
  var changed = false;
  if (variant.tin != ebm.tinNumber) {
    variant.tin = ebm.tinNumber;
    changed = true;
  }
  final bhfId = ebm.bhfId.trim();
  if (bhfId.isNotEmpty && variant.bhfId != bhfId) {
    variant.bhfId = bhfId;
    changed = true;
  }
  return changed;
}
