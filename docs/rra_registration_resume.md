# RRA item registration: resume instead of re-create

A new item reaches RRA in four steps: `saveItems`, a branch SAR number, the opening stock-in (`saveStockItems`, type 06) and `saveStockMaster`. When RRA stops answering half way, Flipper finishes the item later instead of registering it again.

- **`rraRegState`** on the Ditto variant is how far it got. `null` = registered before 2027-01, never re-registered. `pending` / `itemSaved` / `done` are the only values, pinned by the DB check `variants_rra_reg_state_check`: any other value makes data-connector stop syncing that variant. Always write `RraRegState.*` (`supabase_models/.../variant.model.dart`, tested exactly in `variant_rra_reg_fields_test.dart`).
- **Ditto-only.** `rraRegState`, `rraOpeningQty` and `rraSarNo` are `@Sqlite(ignore) @Supabase(ignore)` and stay out of `toFlipperJson` (it is also the RRA payload and the full-doc upsert). Only targeted `UPDATE variants SET … WHERE _id` in `rra_reg_state_store.dart` write them. data-connector mirrors them to `rra_reg_state` / `rra_opening_qty` / `rra_sar_no`.
- **Who tracks:** both `addVariant` mixins (products, imports, purchases, bulk) pass `trackRegState: true`. Hotel rooms stay untracked, with the old retries.
- **No reply** (`RwApiResponse.isNoReply`, 5xx, timeout, unreachable) throws `RraNotAnsweringException` at once, with no retry. The product screen closes with an amber "Saved. RRA is not answering; Flipper will send it automatically."
- **What resumes it** (`trigger` on `rra_item_failed` / `rra_item_resumed`):
  - `save`: a user save resends `saveItems` even for `itemSaved`, since the name or price may have changed;
  - `retry_60s`: one resume 60 s after a no-reply save;
  - `pay`: POS Pay sends `saveItems` for a `pending` item before signing;
  - `after_sale`: an `itemSaved` item just sold;
  - `sweep`: `rra_resume_sweep.dart`, 30 s after first paint and every 15 min, at most 20 items, stopping at the first no-reply.
- **One run per variant:** `withRraVariantLock` inside one till. Save and Pay wait for it; the sweep and after-sale skip a busy one.
- **One till at a time:** every till runs the resumes and the sweep on the same documents, so a background run writes a lease (Ditto-only `rraLeaseBy` = a random per-launch id, `rraLeaseUntil` = now + 10 min), waits 5 s for a claim another till made at the same moment to merge in, reads it back and sends only if the lease is still its own. Another till's unexpired lease is skipped. A save takes the lease too; a save that finds another till's lease sends only `saveItems` and leaves the stock steps to that till.
- **Stock-in once** (Ditto-only `rraStockIn`: `sending` / `accepted` / `failed`, written before and after the 06): one RRA accepted is never sent again (a failed master resumes with the master only); one sent with no answer goes again under the **same** SAR (`rraSarNo`), as the in-call retry did before; one refused or never sent takes a new branch SAR. data-connector keeps only Supabase columns, so `rraStockIn` stays on the device mesh.
- **Legacy items** (`stockSynchronized == false`, no state) are finished only if touched in the last 14 days, and get **only their stock master** (today's stock), never a second stock-in. Which step they stopped at is not known, a product made by data-connector's Products API looks the same (its stock-in already went), and the local sales history is evicted after 30 days, so an opening quantity cannot be rebuilt.
