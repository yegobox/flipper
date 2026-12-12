# File storage: Cloudflare R2 via data-connector

AWS S3 and Cognito are gone. Product images and receipt PDFs live in Cloudflare R2.

## How it works
- The app holds **no** storage credentials. `R2StorageService`
  (`packages/flipper_models/lib/services/r2_storage_service.dart`) asks data-connector
  `POST /api/files/presign` `{op, kind, branchId, name, contentType?}` for a short-lived
  presigned URL, then PUTs / GETs / DELETEs that URL directly.
- Keys are unchanged: `public/<kind>-<branchId>/<name>`. `kind` is `branch` (product images)
  or `invoices` (receipt PDFs).
- A device may only name its own branch; the connector answers 404 otherwise.

## Offline contract (do not break)
Storage must never block or fail a sale, a product save or a receipt view.
- Every call is time-boxed (presign 8 s, transfer stall 30 s). Anything that looks like "no
  network" (socket, DNS, timeout, 5xx, **Local mode**) is `R2NetworkException`: queue it and carry on.
  A definite refusal (4xx) is `R2RejectedException`: retrying cannot help.
- Presigning needs the network, so it happens at transfer time, never at save time.
- Retrying is done by the queues that already existed:
  - receipt PDFs: `ReceiptSyncService` (`pending_receipt_uploads`), via `uploadReceiptPdf`;
  - images: `Assets.isUploaded` + `syncOfflineAssets`. A picked image that cannot upload is saved
    locally (`saveImageLocally`) and uploaded later;
  - deletions: `AssetSyncService` pending-deletions list, via `removeStoredFile`.
- Reads are cache first (local file), network only on a miss. `DownloadQueue` runs the byte
  transfer in a background isolate (`downloadToFileInBackground`); only the presign stays on the
  UI isolate.
- Local mode (`LocalMode.isOn`) skips storage entirely.

## Server setup
data-connector needs `R2_ACCOUNT_ID`, `R2_BUCKET_NAME`, `R2_ACCESS_KEY_ID`,
`R2_SECRET_ACCESS_KEY` (see its `.env.example`). Files that lived in S3 were not migrated.
