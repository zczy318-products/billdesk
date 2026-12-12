# Billdesk Mobile (Qingzhang)

A Flutter mobile app for capturing receipts and electronic invoices, reviewing extracted fields against the original document, syncing with a local desktop workspace, and exporting a reviewed CNY ledger to Excel. The standalone inbox runs offline without a server or account. Pairing with a local desktop workspace enables shared intake, durable background submission, and server-verified member approval attribution.

Android uses on-device PP-OCRv5 mobile models through `paddle_ocr_flutter`. iOS uses Apple's on-device Vision text recognizer. Field extraction and category suggestions run locally without calling external cloud services.

## Native Share & File Intake

- **iOS Share Extension & Files / Open In**:
  - Host bundle identifier: `com.billdesk.billdeskMobile`
  - Share Extension bundle identifier: `com.billdesk.billdeskMobile.ShareExtension`
  - Shared App Group: `group.com.billdesk.billdeskMobile`
  - Supports PDF, PNG, JPEG, WebP, and camera images (bounded ImageIO conversion to JPEG) up to 20 MB per file and 20 items per batch, processed sequentially inside the Share Extension to stay within iOS extension memory limits.
  - Also registers `CFBundleDocumentTypes` for PDF and images so users can open receipts from Files, AirDrop, Mail, or WeChat directly in Qingzhang on cold or warm launch.
  - Staged receipts are copied atomically into the shared App Group / local inbox (`payload.<ext>` + `meta.json`) and acknowledged only after durable local persistence in SQLite.
- **Android Share & Open With**:
  - Registers `ACTION_SEND`, `ACTION_SEND_MULTIPLE`, and `ACTION_VIEW` for `application/pdf` and `image/*` on `MainActivity`, copying shared content URIs safely into app-private storage on cold or warm launch.

## Run & Build

Use Flutter 3.47 or compatible, with Android SDK or Xcode installed.

~~~sh
flutter pub get
flutter run
~~~

Build an installable ARM64 Android APK:

~~~sh
flutter build apk --release --target-platform android-arm64
~~~

For iOS, both `Runner` (`com.billdesk.billdeskMobile`) and `ShareExtension` (`com.billdesk.billdeskMobile.ShareExtension`) require the `group.com.billdesk.billdeskMobile` App Group entitlement under automatic signing. Select your own team in Xcode for both targets.

## Workflow

1. **Fast camera capture & streamlined inbox**: Tap **拍照收票** for rapid photo-after-photo capture (each photo is saved and recognized immediately; cancelling the camera preserves previous receipts and edits), **导入文件** for PDF or image files, or **相册多选** for multi-select gallery imports.
2. **Durable sync & OCR separation**: On-device OCR status (`pending` / `review` / `failed` / `approved`) is tracked independently from workspace transmission state (`local` / `pending` / `sending` / `sent` / `failed`). Offline captures survive app restarts and resume transmission automatically once the workspace is reachable. OCR failures remain visible on both phone and desktop instead of being masked as ready-to-review rows.
3. **Fast local search**: Filter inbox or ledger records immediately by supplier, invoice number, item description, or filename fallback.
4. **Lightweight edit, review & verifiable operator attribution**:
   - New phone pairings bind the device to an active workspace member chosen by the administrator in desktop **Settings → Devices and sync → Manage phones**.
   - Formal approval (`approve=true`) records the server-verified member email (`docs.approved_by` and `history_actors`) and never trusts client-supplied operator headers or names.
   - **Legacy device compatibility & migration**: Existing paired phones created before member binding (`devices.owner_user_id IS NULL`) continue reading, uploading, and saving drafts without losing data or inventing fake identities. Formal approval from an unbound phone is rejected server-side until an administrator binds an active member to that existing device in desktop **Settings → Devices and sync → Manage phones** (using `PATCH /api/devices/{id}` without re-pairing). If a bound member is deactivated, their bound device token is immediately invalidated (HTTP 401).
   - **Standalone mode & older servers**: Standalone offline approvals are explicitly labeled local-only (not verified member identities). If paired with a pre-0.4.2 server that omits `operator_recorded`, the mobile client explicitly discloses that no verified operator identity was recorded.
   - **Batch local submit**: Paired devices can submit multiple existing standalone receipts into the shared workspace via **批量提交本机单据**.

## Backend Rollback Compatibility

The backend schema keeps the legacy 4-column `history(doc, stamp, action, fields)` table intact and stores per-event operator metadata (`actor_email`, `actor_device`) in a separate `history_actors` table, while adding nullable/defaulted columns on `docs` (`approved_by`) and `devices` (`owner_user_id`). Locally hosted SQLite databases upgraded to 0.4.2 can therefore still be opened and written to cleanly if rolled back to an earlier 0.4.1 packaged desktop backend.
