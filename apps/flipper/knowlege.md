# When editing code, remember to avoid regression as much as you can do this:
- Look at the old feature implementation improve it but do not ever break it
- Document change in knowlege.md

## 2026-12-01: PIN → code field is one request again
- **Symptom:** on a new machine the code field took a long time to appear after the PIN, and verifying was slow. It used to be instant.
- **Root cause:** waits piled up in front of `requestSmsOtp` in `pin_login.dart`: the QR-teardown wait (≤2 s, #545), a server PIN lookup + connectivity probe (07-23 fix below, then #684 made the lookup always hit `/v2/api/pin` on a cache miss), and on submit a second `/v2/api/pin`. `configureSystem` also ran `firebaseLogin()` and `ensureAccessToken()` one after the other. turbo replied only after 4 Supabase reads and the SMS send.
- **Fix:** `pin_otp_request.dart` `requestPinOtp`: local-only PIN lookup (`getPin(localOnly: true)`); probe only when a PIN is cached (offline login unchanged); otherwise the code request goes out at once with the server lookup beside it, reused on submit (`_pinRecordForSubmit`). Teardown waits only before an actual sign-in. `configureSystem` runs both sign-ins together.
- **Regression prevention:** `flipper_login/test/pin_otp_request_test.dart` fails if anything is awaited before the code request on a new device, or if a cached PIN offline stops signing in without a code. Don't put a lookup, probe or delay in front of `requestSmsOtp`; start it beside the request instead. Keep the unknown-PIN error (`NeedSignUpException` from the lookup) winning when the code request fails.

## 2026-07-23: Offline PIN Login Regression Fix
- **Root cause:** Local `getPin` looked up Brick `pins` by `userId == typedPin`, but users type `pins.pin` digits. After identity realignment, `userId` is the API user id, so offline cache misses fell through to HTTP and failed.
- **Also:** PIN MFA login never reliably cached the PIN digits for reuse; offline auth only read Ditto `user_access` (often missing after logout); MFA/TOTP always required network.
- **Fixes:**
  - `CoreSync.getPin` / `_findLocalPinForLogin`: look up by `pin` first, then `userId`; on network errors return the local PIN when present.
  - `savePin` updates the `pin` field on existing rows; `login()` caches the PIN after auth.
  - `_authenticateUser`: re-init Ditto offline, match business by id/serverId, Brick businesses/branches fallback; require tenant data before offline success.
  - `pin_login` + `MfaProvider`: when offline and local PIN matches, skip MFA and call `login(forceOffline: true)`.
- **Regression prevention:** Never look up login PIN cache only by `userId`. Offline path must work from Brick PIN + local tenant data after one successful online login with the same PIN.

## 2025-04-15: Login Dialog & Navigation Improvement
- Improved the login flow loading dialog in `login.dart`:
  - The loading dialog now remains open until after navigation is triggered, preventing flicker or premature dismissal.
  - Used `WidgetsBinding.instance.addPostFrameCallback` to ensure the dialog closes only after navigation starts.
  - The dialog is also closed on error to prevent it from lingering.
- This change follows the regression-avoidance rule: it preserves the old working behavior and only improves reliability and UX.
- No old code was deleted; only improved for timing and robustness.

## 2025-04-15: Offline PIN Login Restoration & Safeguard
- **Restored and hardened offline PIN login:**
  - Ensured that PIN login works even when offline by always retrieving the PIN and user data from local storage if available.
  - Updated `_getPin` and `_authenticateUser` logic to allow forced offline login, regardless of network status or debug mode, if a valid local PIN exists.
  - Patched business/tenant conversion and boot logic to handle missing/null fields gracefully, using safe defaults for all required fields.
  - Explicitly mapped only the fields present in the API and model, using correct types to prevent type errors and regressions.
- **Regression prevention:**
  - Offline login logic and business mapping must never be broken by future changes. Always test offline PIN login when modifying login or boot flows.
  - If you update business or user models, ensure that all required fields are populated for both online and offline scenarios.
- **How to avoid breaking offline login in the future:**
  - When changing login or boot logic, always run integration tests for offline PIN login.
  - If you add fields to business/user models, provide safe defaults in both online and offline construction.
  - Document all changes related to login and offline flows here.

## 2025-04-16: Repository Performance Optimization
- **Optimized Repository initialization in `packages/supabase_models/lib/brick/repository.dart`:**
  - Removed automatic database backup during initialization to improve startup performance
  - Added `configureDatabase` parameter to `initializeSupabaseAndConfigure` to control database configuration timing
  - Removed unused `ConnectionManager` to reduce overhead
  - Reduced delay in `performPeriodicBackup` from 500ms to 100ms
  - Improved error handling and recovery logic
  
- **How to maintain performance in future edits:**
  - **DO NOT** re-enable automatic backups during initialization - backups should be explicitly called later
  - **DO NOT** add long delays in initialization methods
  - If you need to add new initialization steps, consider making them configurable with parameters
  - Keep database configuration separate from essential initialization steps
  - Use `PlatformHelpers` consistently for platform-specific code

- **For maximum startup performance:**
  - Consider passing `configureDatabase: false` to `initializeSupabaseAndConfigure` and calling `Repository().configureDatabase()` later
  - Use `Future.microtask` for non-critical initialization as done in `_initializeSupabase()`
  - Consider moving database operations to background isolates for heavy operations

  - Create a view for singular table names
  ```sql
  -- First drop the view if it exists
  DROP VIEW IF EXISTS branch;
  
  -- Create a view with the singular name that points to the plural table
  CREATE OR REPLACE VIEW branch AS 
  SELECT * FROM branches;
  
  -- If you have multiple foreign key constraints and get a PGRST201 error, use this approach:
  -- 1. Drop the conflicting constraint (be careful!)
  ALTER TABLE stock_requests DROP CONSTRAINT IF EXISTS fk_stock_requests_branch_id;
  
  -- 2. Or rename one of the constraints to make it clear which one to use
  -- ALTER TABLE stock_requests RENAME CONSTRAINT fk_stock_requests_branch_id TO fk_branch_id_old;
  ```
  
  - This is important when you have a model in singular form (like `Branch`) nested into another model (like `InventoryRequest`)
  - The view allows PostgREST to find the relationship between tables with singular/plural naming differences
  - If you get a PGRST201 error about multiple relationships, you need to either drop one constraint or use the specific relationship name in your query
  - Know this https://github.com/GetDutchie/brick/blob/main/packages/brick_offline_first/lib/src/offline_first_repository.dart#L246-L283 is available so leverage it in future.