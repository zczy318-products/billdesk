# Billdesk

**English** · [简体中文](README.zh-CN.md) · [Español](README.es.md) · [العربية](README.ar.md) · [Português (Brasil)](README.pt-BR.md) · [Français](README.fr.md) · [Deutsch](README.de.md) · [日本語](README.ja.md) · [한국어](README.ko.md)

Billdesk is a local-first invoice workbench. Use the Flutter desktop app to import, classify, review, link and export invoices and receipts. The workspace service stores originals, extracted fields and review history in SQLite on the computer running the service. A phone can pair with it to capture receipts for the same ledger.

![Billdesk overview with monthly totals by company and expense category and a six-month trend](docs/screenshots/overview-en.png)

*The desktop app supports English and Simplified Chinese. All screenshots use fictional data.*

<details>
<summary>View the inbox and invoice review screens</summary>

![Two imported documents awaiting review in the inbox](docs/screenshots/inbox-en.png)

![An original invoice beside the fields extracted for review](docs/screenshots/review-en.png)

</details>

Start with the [Chinese desktop quickstart](docs/quickstart.zh-CN.md). Use fictional documents for a first run. To run from source, see [service setup](#start-the-shared-service-from-source). For a shared ledger, see [office network setup](#open-the-workspace-on-the-office-network).

**Community source preview [v0.5.0](CHANGELOG.md)** uses [build 11](mobile/pubspec.yaml) and the [Apache License 2.0](LICENSE). This preview ships as source only. To try it locally, follow the [desktop build instructions](#build-and-package-on-macos) or [run the service](#start-the-shared-service-from-source).

Read [Data and privacy](PRIVACY.md) before connecting a provider or sharing a ledger. Use [private security reporting](SECURITY.md) for suspected vulnerabilities. For other changes, see [Contributing](CONTRIBUTING.md).

## Desktop settings and interface language

Open **Settings** with the gear in the top right, **Command + ,** on macOS or **Ctrl + ,** on Windows and Linux. Under **General**, choose Simplified Chinese or English. The globe menu remains on the sign-in screen and in the mobile inbox.

After signing in, open **Settings → Appearance** on desktop or the palette button in the web workbench. Choose top navigation or the modern sidebar, a color theme (Classic, Jade, Indigo or Midnight), brightness (System, Light or Dark) and density (Standard or Compact). Changes apply immediately. Each desktop installation and browser remembers its own choices per account. New accounts start with the modern Jade layout. Existing accounts keep Classic and their previous brightness. **Restore appearance defaults** returns to the defaults for your account.

**Workspace connection** lets you test a local or office address before switching. **About Billdesk** shows the app version, update channel and license texts. Local builds without an update feed show the channel status. Administrators can manage **Data and backups**, **Devices and sync**, **Recognition and AI**, **Invoice mailbox** and **Integrations**. The service reads Odoo credentials from its environment. The Odoo status check validates those settings locally without contacting Odoo.

Billdesk starts in Simplified Chinese. The invitation page, phone pairing page and optional web workspace have a language selector. Each app and browser origin remembers its own choice. Save any edits before switching languages in the web workspace, which reloads the current page.

The choice affects interface labels and supported service messages. Original documents, recognized text, company names, saved classification values and spreadsheet formats stay unchanged.

## Data and backups

A source service uses `data/` by default. The packaged desktop app starts its backend with `billdesk-workspace` in application support unless `BILLDESK_DATA` is set. The service starts a separate HTTPS phone listener on loopback and the selected network address even when office sharing is off.

Desktop OCR runs on the service host. If enabled and requested, **AI fill** sends recognized invoice text to the configured provider. The service saves the AI key and mailbox password in local plaintext `data/*.secret` files with POSIX mode `0600`. Restrict access to the service account and its files.

Under **Settings → Data and backups**, administrators can create encrypted SQLite snapshots and restore selected ledger tables. These snapshots exclude separate credential files. A full directory copy can include the live database, plaintext secrets and backup key together. See [backup and recovery boundaries](PRIVACY.md#backup-and-recovery-boundaries).

## Invoice intake

Upload a PDF, photo or invoice XML to the inbox. The service reads embedded PDF text and supported XML directly and uses local OCR for scans. It recognizes mainland Chinese electronic VAT invoices, English-language commercial invoices, and Peppol BIS Billing 3 UBL invoice and credit-note files. OFD and unrecognized XML originals remain available for review. Peppol support covers file import.

Review the invoice total, currency and issue date before approving an expense. Paid amounts and balances are separate fields. Ambiguous dates and currencies need confirmation. Quotes, pro formas and credit notes stay outside ordinary expenses. Matching PDF and XML originals share a record, and conflicting originals are flagged for review. The ledger groups totals by currency and includes the currency on each exported row. The current Odoo vendor-bill draft integration accepts CNY only.

### Client attribution and classification

An administrator can add client companies to the shared workspace. Import a file as usual, or choose a client before importing or capturing it. Billdesk compares the buyer and seller with the catalog. A buyer match indicates a purchase and a seller match indicates a sale. Competing identities or disagreement with the selected client go to review. The reviewer can inspect the reason and explicitly choose the owner.

Each invoice has one owner, one business direction, a document kind, an expense category, and multiple optional project tags. Tags support grouping and do not split or multiply the invoice amount. During review, a member can opt in to a rule for the selected client, supplier and item keyword. The rule supplies the corrected category and tags on later matching invoices. Filter the inbox or reviewed ledger by those dimensions and export the approved selection to CSV or Excel.

Client labels are dimensions within the existing shared workspace. Workspace membership and device pairing govern access, and an administrator can limit a member to specific company entities (see **Members**). The Odoo vendor-bill connector accepts a classified invoice only for a purchase belonging to the configured Odoo company.

## Repository layout

- [Desktop service](serve.py) provides the local API shared by the Flutter clients. The service resources in `resources/` include translations, the phone pairing page and the member invitation guide. The [legacy web workbench](static/) is optional.
- [Alibaba Cloud page scripts](browser/aliyun/) read invoice lists, details and PDFs in the connected browser.
- [Flutter app](mobile/) contains the macOS, Windows, Linux desktop workbench and the Android/iOS mobile clients, with shared sample bills under `mobile/assets/samples/` when included.
- [Desktop packaging](scripts/package_desktop.py) bundles the backend. The [macOS verification script](scripts/verify_macos_app.py) exercises a packaged app with temporary data.

Keep local workspaces (`data/`), downloaded OCR weights (`models/`) and packaged builds (`releases/`) out of the source archive.

## License

Billdesk is licensed under the [Apache License, Version 2.0](LICENSE). The bundled Barlow Condensed font uses the [SIL Open Font License 1.1](mobile/assets/fonts/OFL.txt). See [third-party notices](THIRD_PARTY_NOTICES.md) for dependency, native library and model checks before distributing a build.

## Flutter desktop workbench

The Flutter app in `mobile/` launches the native desktop workbench on macOS, Windows, and Linux while preserving the original mobile inbox on iOS and Android.

- **Authentication.** The desktop uses member sessions (`/api/auth/*`, `billdesk_session`). Paired phones use separate device tokens.
- **Backend lifecycle.** On launch, the desktop app probes the configured workspace URL (`http://127.0.0.1:8876` by default, overridable via `BILLDESK_DESKTOP_URL` or the in-app workspace switcher). If an existing Billdesk service is already running, the desktop app reuses it and never terminates it on exit. Otherwise, on loopback targets, it discovers and launches `serve.py` from the bundled `backend/` directory (or repository root during development) and shuts down only its own child process on exit.
- **Local delivery.** Local desktop packages default to no online update feed. To rehearse signed updates locally against a disposable test keypair and local feed, use `scripts/rehearse_local_update.py`.

### Desktop and shared service modes

| Installation | Startup | Browser at the workspace address |
| --- | --- | --- |
| Standalone desktop | Open Billdesk. It starts the bundled service and reads its own setup code on first launch. | Desktop connection instructions and a copy button for member invitations |
| Existing office or local service | Run `serve.py` independently and connect from the desktop app. | Legacy workbench when its files are installed, or the invitation guide with `BILLDESK_LEGACY_WEB=0` |
| Desktop with browser compatibility | Add `--legacy-web` to `scripts/package_desktop.py` when building. | Legacy workbench, including browser sign-in and activation |

Choose the compatibility package for users who still rely on the browser. The default package omits `static/`. To turn the workbench back on, use a build containing those files and remove `BILLDESK_LEGACY_WEB=0` from the service environment. Apply the setting to the process running `serve.py`. An app that reuses an existing service leaves its configuration intact. Keep the same workspace data directory when switching modes.

The switch leaves the local API, office HTTPS listener, permissions and separate phone listener intact. The phone camera can still open the pairing page. For development, `BILLDESK_AUTOSTART=0` limits the desktop app to existing services.

New workflow development targets Flutter. Maintain the legacy workbench for compatibility and security fixes during the transition. Desktop review covers buyer and supplier details, tax IDs, document type, subtotal, paid amount, balance and all six expense categories. Batch review supports individual company confirmation and the shared invoice type list. The desktop file picker supports multiple files. Browser drag-and-drop and inline browsing of multiple originals remain differences to check before retiring the web workbench.

<a name="build-and-package-on-macos-arm64--built-and-verified"></a>

### Build and package on macOS

For a local Apple Silicon build, first complete the [source setup](#start-the-shared-service-from-source) to create `.venv` and download the models. Install Flutter, Xcode, `uv` and a standalone relocatable Python 3.11 (`uv python install 3.11 --python-preference only-managed`). Run the commands from the repository root with an unused `releases/macos/Billdesk.app` destination. The resulting local package needs a [native library and model review](THIRD_PARTY_NOTICES.md#findings-from-a-local-macos-preview) before redistribution.

```sh
cd mobile
flutter pub get
flutter build macos --release
cd ..
mkdir -p releases/macos
cp -a mobile/build/macos/Build/Products/Release/Billdesk.app releases/macos/Billdesk.app
.venv/bin/python scripts/package_desktop.py \
  --platform macos \
  --app releases/macos/Billdesk.app \
  --build-runtime \
  --models models \
  --macos-pkg releases/macos/Billdesk-local.pkg
```

`--macos-pkg` also creates a local Installer package targeting `/Applications/Billdesk.app`. It stages only the app bundle. The package is unsigned and the app uses a local ad hoc signature. Omit this option to build only the app.

Keep this build local. The separate macOS distribution path uses `--public-opencv` with a frozen runtime. See the [release checklist](docs/release-checklist.md#macos-apple-silicon-installer) for the inventory, license and verification steps.

The bundled interpreter is under `Contents/Resources/backend/runtime/bin/`. Verify the signature and launch on the target system. Override discovery during development with `BILLDESK_PYTHON`, `BILLDESK_BACKEND_DIR`, `BILLDESK_MODELS`, or `BILLDESK_DATA`.

### Windows and Linux standalone builds

Build on the target OS with Flutter and `uv`. From the repository root, run `uv python install 3.11` to obtain a standalone interpreter. Prepare the `models/` directory with [model setup](setup_models.py). The `--build-runtime --models models` options include Python and the offline OCR models in the desktop bundle. Verify each target build independently before distribution.

- **Windows x64.** Install Visual Studio with the Desktop development with C++ workload and CMake. Run these commands in PowerShell.

  ```powershell
  Set-Location mobile
  flutter build windows --release
  Set-Location ..
  uv run --no-project --python 3.11 python scripts/package_desktop.py --platform windows --app mobile/build/windows/x64/runner/Release --build-runtime --models models
  ```

  Verify the native installer or bundle, backend launch and shutdown on Windows.

- **Linux.** Install GTK 3 development headers (`libgtk-3-dev`), Clang, CMake, Ninja and `pkg-config`. On ARM64 the packager adds a PaddlePaddle CPU wheel source for the embedded runtime.

  ```sh
  cd mobile && flutter build linux --release && cd ..
  python3 scripts/package_desktop.py \
    --platform linux \
    --app mobile/build/linux/x64/release/bundle \
    --build-runtime \
    --models models
  ```
  (Replace `x64` with `arm64` on ARM64 Linux hosts.)

## Start the shared service from source

To run the service separately for development or an office installation, use Python 3.11. The following commands use a POSIX shell. Installation downloads dependencies and the PP-OCRv5 detection and recognition models.

```sh
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python setup_models.py
```

Start the service from the repository root. For development, choose a disposable `BILLDESK_DATA` directory, set `BILLDESK_LAN_IP=127.0.0.1` and check that the ports are free.

```sh
.venv/bin/python serve.py
```

Open the Flutter desktop app. Use **Connection settings** on the sign-in screen to connect to another workstation over HTTPS. For a separately started service, copy the setup code from `bootstrap.token` in the service data directory and create the administrator with a company email and password. The desktop app fills this field automatically only for a local service it started. Keep the code private. The service removes it after setup.

The administrator's email domain is the workspace domain. In **Members**, enter a colleague's company email and select **Invite from my work email** to open a draft in your default email app. The recipient, subject and one-time activation link are filled in. Choose your company account as the sender and send the email. If you use webmail without a default email app, you can copy the message into webmail. Sending this invitation needs no SMTP configuration in Billdesk.

The invitation expires in 72 hours. On the desktop sign-in screen, use **Connection settings** to select the workspace address from the invitation. Choose **Activate with link**, paste the full link, verify the email and set a password. The app checks the workspace address before sending the token. Disabling a member revokes their workspace sign-in sessions. A disabled member’s linked phones also lose workspace access. Manage separate device credentials under **Settings → Devices and sync**.

In **Members**, use **Assigned entities** to control access. **All entities** is the default. Choose **Selected entities** to restrict access to specific companies and optionally enable **Allow access to unassigned invoices**. These limits apply to the review queue, exports, monthly summaries, Odoo status and mailbox log. An upload assigned to another company stays in the workspace for authorized colleagues. Administrators have full access. Merging a client moves its access grants to the target. Deleting a client removes them.

A paired phone follows its linked member's access. A legacy phone without a linked member retains broad read access and can upload files and save drafts, but cannot approve them. Bind it to a member or revoke it under **Settings → Devices and sync**.

After signing in, choose PDFs or images from the inbox. Review the fields beside each original and approve a bill to include it in the Excel export. Use fictional receipts for testing. Files are limited to 20 MB each. Desktop PDFs support up to 25 pages. Embedded PDF text is read locally. Scans and photos use the local PaddleOCR models.

### Open the workspace on the office network

To share a ledger with other desktop clients, configure an internal DNS name for the host computer and a TLS certificate trusted by those computers. Colleagues enter the office HTTPS address under **Connection settings** in the desktop app. Replace the example host and certificate paths below.

```sh
BILLDESK_WEB_ORIGIN=https://ledger.example.com:8878 \
BILLDESK_WEB_CERT=/path/to/certificate-chain.pem \
BILLDESK_WEB_KEY=/path/to/private-key.pem \
.venv/bin/python serve.py
```

The service listens on the selected LAN adapter and the port in `BILLDESK_WEB_ORIGIN`. Set `BILLDESK_LAN_IP` to the office interface address when the computer has multiple adapters. Allow that port from the office network. The loopback desktop API and phone listener use separate ports. Use the office URL for invitations to colleagues.

## Odoo 18 draft vendor bills

A signed-in workspace member can send an approved CNY bill to self-hosted Odoo 18 Community as one draft vendor bill (`account.move`, `in_invoice`). The connector reads existing master data and creates that draft. It does not post, edit, or delete bills, and it does not create companies, vendors, taxes, accounts, or journals. Paired phones do not expose this API.

Test the [connector](odoo_vendor_bills.py) against a disposable Odoo database before using it with accounting records. If a response is lost, check the existing draft and submission status before retrying.

### Limits

- Target is self-hosted Odoo 18 Community over XML-RPC. The URL is the site root. The connector calls `/xmlrpc/2/common` and `/xmlrpc/2/object`. Odoo Online and other major versions are out of scope.
- The connector accepts one tax-excluded percentage and rounds half-up to 0.01. Net 100.00 at 6% is tax 6.00 and total 106.00. The created draft is read back and must match.
- Price-included, group, compound, fixed, division, and split taxes are rejected. A blank tax is rejected. Enter `0.00` or the known tax before sending. Explicit `0.00` creates a line with no tax.
- The company currency must be active CNY with rounding 0.01. The vendor must already exist under that exact name, be a supplier, and have no fiscal position.
- More than one purchase journal requires `BILLDESK_ODOO_PURCHASE_JOURNAL`. More than eight purchase taxes requires `BILLDESK_ODOO_PURCHASE_TAX` set to one exact tax name.
- On repeat sends the connector checks the Billdesk marker and stored Odoo ID. It also checks for an existing vendor bill with the same supplier and invoice number. Review conflicts and remote edits in Odoo. Posting stays a manual step.

### Access

Use a dedicated existing Odoo user in the target company. That user must be able to read the company, CNY, vendor, expense account, purchase journal, purchase tax, and invoice tax repartition lines, and to create a draft vendor bill. Store that user's API key only in the server process environment.

These Billdesk routes require a member session.

- `GET /api/odoo/vendor-bills?doc_id=1&doc_id=2` reads status. At most 200 ids.
- `POST /api/odoo/vendor-bills` with `{"doc_ids": [1, 2]}` sends drafts. At most 10 ids.

### Environment

Set these on the process that runs `serve.py`. The example uses placeholders. Supply the API key through protected process configuration. HTTPS is required except on loopback (`http://127.0.0.1:8069`, `http://localhost`, or `http://[::1]:8069`). Do not put a user, key, query string, or `/xmlrpc` path in the URL. Timeout is optional, from 3 to 30 seconds. The default is 15.

```sh
export BILLDESK_ODOO_URL=https://odoo.example.test
export BILLDESK_ODOO_DB=your_database_name
export BILLDESK_ODOO_LOGIN=your_xmlrpc_user
# Supply BILLDESK_ODOO_API_KEY through the service environment.
export BILLDESK_ODOO_COMPANY='Exact Company Name'
export BILLDESK_ODOO_EXPENSE_ACCOUNT=6401
export BILLDESK_ODOO_PURCHASE_TAX='Purchase 6%'
export BILLDESK_ODOO_PURCHASE_JOURNAL=BILL
export BILLDESK_ODOO_TIMEOUT_SECONDS=15
.venv/bin/python serve.py
```

`BILLDESK_ODOO_PURCHASE_TAX` and `BILLDESK_ODOO_PURCHASE_JOURNAL` may be omitted when Odoo has one matching purchase tax and one purchase journal.

### Send a draft

1. In Odoo, confirm the company, CNY, vendor, expense account, purchase journal, and a single tax-excluded percentage tax.
2. In Billdesk, verify the supplier, invoice number, date, description, gross amount, and tax before approving the CNY bill. Enter an explicit zero for a confirmed zero tax.
3. Quit Billdesk if it is running a local backend it started itself.
4. Export the variables and start `serve.py`. Then open Billdesk. It reuses `http://127.0.0.1:8876` and does not stop that process on exit.
5. Send from a member session. If the response is lost, reconcile the draft in Odoo before retrying. Review and post the draft in Odoo.

### Packaged backend

The desktop app copies its own process environment into a backend it starts, and adds `BILLDESK_DATA`, ports, and cache paths. A launch from Finder or the Start menu may lack variables exported in a terminal. Prefer the separate `serve.py` above so the app reuses a process that already has the Odoo variables.

Point that process at the same ledger. A packaged app uses `BILLDESK_DATA` when it is set. Otherwise it uses the application support directory `billdesk-workspace`. A source checkout uses `data/` next to `serve.py`.

To start a bundled backend manually, use the interpreter for your platform with its working directory set to the bundled `backend` folder.

```sh
# macOS: Billdesk.app/Contents/Resources/backend
./runtime/bin/python3.11 -B serve.py
# Linux: <bundle>/backend
./runtime/bin/python3.11 -B serve.py
# Windows: <bundle>\backend
.\runtime\python.exe -B serve.py
```

Export the same `BILLDESK_ODOO_*` variables first, and set `BILLDESK_DATA` to the existing workspace directory. Do not write secrets into the app bundle.

Check the connector from a source checkout.

```sh
.venv/bin/python -m unittest discover -s tests -p test_odoo_vendor_bills.py
```

## Invoice sources

Open **Sources** in the desktop workspace. Under **Online platforms**, choose **Alibaba Cloud** or **Mail intake**. Under **Files and devices**, use the **Intake folder** or **Local files**. Administrators can also pair a phone. In the inbox and reviewed ledger, **All sources** filters by the import origin recorded on each document.

The [Flutter source catalog](mobile/lib/desktop/desktop_sources.dart) lists the desktop integrations. In the legacy web workbench the [source catalog](static/sources.js) registers each panel at `#sources/<key>`. An additional online provider supplies its own panel and controller for its sign-in, list and download workflow. The controller receives `setActive(true)` when the user opens that source and `setActive(false)` on departure. Upload and pairing entries invoke their existing workspace actions directly.

### Multiple invoice mailboxes

In **Settings → Invoice mailbox**, administrators can add any number of IMAP mailboxes. Set a folder or Gmail label, initial lookback and polling interval for each one. Test the connection and save. Upgrades retain the original mailbox, app password and sync position.

In **Sources → Mail intake**, members can check each mailbox’s history, fetch one mailbox or choose **Fetch all**. Pausing affects automatic checks only. A failed connection leaves the other mailboxes running. Billdesk reads mail without changing its read state and imports identical attachments only once across the workspace. Removing a mailbox keeps imported documents and recent history.

### Download links and visual checks

In **Settings → Invoice mailbox**, enter the exact HTTPS download hosts for a mailbox (up to 20, comma-separated, no paths, wildcards or ports). Optionally restrict From addresses. Leave hosts blank to disable. Only newly fetched messages are scanned. Direct files and one static link page are supported. Add every trusted redirect host. Login screens, CAPTCHAs and JavaScript-only pages require manual import. Check the intake log for skipped or failed downloads.

In **AI fill**, enable a provider and set a compatible vision model (Bailian defaults to `qwen3-vl-plus`). Open a pending image or PDF with recognized text and select **Check image**. Confirm the destination before sending page images. Compare highlighted values against the original and edit manually. Up to five pages and 8 MiB of re-encoded images are supported. See [Privacy](PRIVACY.md).

## Fixed invoice delivery folder

Open **Intake folder** to see or copy the exact directory path under the service data directory. A producer can deliver a finished PDF, XML, OFD or ZIP file. For an atomic handoff, run the following command on the service host.

```sh
.venv/bin/python invoice_drop.py --workspace "/path/to/workspace" "/path/to/download.zip"
```

The publisher stages the file privately and exposes the final name only after the write completes. If the name already exists, it checks that the contents match. The desktop checks this directory while its tab is visible. Select the desired originals and click **Import selected** to send them for review. The originals stay in the delivery folder. The Alibaba Cloud list also has **Export to intake folder** for selected originals. When the visible official order lines account for the entire invoice, this action packages the PDF together with their monthly allocations.

PDFs are limited to 20 MB. ZIPs may contain up to 80 MB of expanded data. An optional UTF-8 CSV at the ZIP root can supply billing allocations. Use the exact filename and headers defined by `MANIFEST` and `COLUMNS` in [invoice_drop.py](invoice_drop.py). Each row references an invoice in that ZIP. Issuer, issue date and gross amount must match its PDF. Missing billing periods stay unknown. Verified allocations appear in the review detail and in a separate worksheet when exporting approved invoices.

## Select Alibaba Cloud invoices

Install `agent-browser` and Chrome or Chromium on the service host. In the Flutter desktop app choose **Sources → Alibaba Cloud** to open the invoice list. The browser holds the signed-in Alibaba Cloud session. For local month searches or review suggestions, run Ollama on the service host with `qwen3:4b`.

### Import issued invoices

Request issuance in the Alibaba Cloud console first. Billdesk uses the signed-in console to retrieve issued originals.

| Stage | Operator action | What the workspace does |
| --- | --- | --- |
| Connect | Choose **Connect to Alibaba Cloud**. If prompted, sign in to the correct account and complete verification in the official Chrome window. | Detects the return from sign-in and loads the list once. Page changes and detail lookups run in background tabs. |
| Find | Browse the pages, or enter one month of issue via **Search with local Qwen**. | Reads the official table and its details using browser scripts. The month search sends the search text and calendar context to local Qwen. The workspace uses the returned calendar month to filter verified issue dates across pages. |
| Select and deliver | Check the desired rows. Choose **Import selected** for the review inbox or **Export to intake folder** to stage originals for later. | Retrieves and verifies the selected PDFs. For staged files, open **Intake folder** and choose **Import selected** when ready. **Invoice record only** saves the visible record and a source screenshot when imported directly. |
| Review | Open **Inbox**, compare fields with the original, then choose **Confirm review**. | The service checks text and amounts locally. Local suggestions and optional provider-based **AI fill** have [different data flows](PRIVACY.md#when-data-moves). The reviewer decides which values to approve. |
| Export | Choose **Export Excel** after review. | Writes the reviewed CNY ledger and, when available, verified consumption-month allocations. An invoice can cover a different month from its issue date. |

**Imported · View** opens the existing ledger entry. It appears in **Inbox** while awaiting review or **Reviewed ledger** after approval. A download or verification error keeps a new row selected for retry.

For a photo or image-only PDF, use the desktop inbox. Pages with insufficient embedded text trigger local PaddleOCR. The phone camera uses on-device text recognition. The browser reads the official invoice table directly.

## Connect the phone

Put the phone running Billdesk and the workspace computer on the same trusted network. Open **Settings → Devices and sync → Manage phones** on the desktop and select the member to link. Choose **Connect to workbench → Scan to pair** on the phone. Scan the QR code or select its image from the phone gallery. Scanning and manual entry share one five-minute, single-use invitation. Keep the link, code and QR image private.

The system camera can also open the QR code in a browser. Copy the invitation, open Billdesk, tap **Paste pairing link**, check the address and confirm. Opening the page does not redeem the invitation. If the browser warns about the local certificate, scan inside Billdesk, which checks the certificate fingerprint. Restart the service after switching networks so new invitations show its current address.

A paired phone submits newly captured originals and OCR fields to the shared inbox. Bills first created offline in the standalone inbox can be selected for submission from the mobile menu. The phone checks for changes while the shared inbox is open. The shared database checks review revisions and matching file hashes. The ledger exports reviewed bills in their original currencies.

Paired phones use TLS, certificate pinning and a revocable device token. Revoke a phone under **Settings → Devices and sync**. Originals already downloaded remain on the phone. The database and workspace identity live in the service data directory. To select a different network adapter, set `BILLDESK_LAN_IP` to its LAN IPv4 address before starting the service.

## Contributing

See the [contribution guide](CONTRIBUTING.md) for branch, test and pull request guidance. Use fictional examples and the relevant [development checks](#development-checks). Follow [SECURITY.md](SECURITY.md) for private reports. Maintainers can use the [source publication guide](docs/source-publication.md) and [release checklist](docs/release-checklist.md).

## Development checks

Run the desktop suite from the repository root after installing the Python dependencies. The invoice browser tests use agent-browser and Chrome or Chromium. The invite test opens an isolated email composer in Playwright Firefox. Install that browser with `.venv/bin/python -m playwright install firefox` to include the test.

```sh
.venv/bin/python -m unittest discover -s tests
node --test tests/*.test.mjs
```

Run the mobile and desktop Flutter checks from `mobile/`.

```sh
flutter pub get
flutter analyze
flutter test
```

Return to the repository root and run the isolated macOS desktop end-to-end checks with temporary ledgers, ephemeral ports and bundled samples.

```sh
.venv/bin/python scripts/verify_macos_app.py --app releases/macos/Billdesk.app
cd mobile && BILLDESK_BACKEND_DIR="$PWD/.." BILLDESK_PYTHON="$PWD/../.venv/bin/python" BILLDESK_MODELS="$PWD/../models" flutter test integration_test/desktop_e2e_test.dart -d macos
```

The optional upgrade rehearsal requires a separate `0.4.1` app bundle. Substitute the path to that bundle below.

```sh
.venv/bin/python scripts/rehearse_local_update.py --app /path/to/0.4.1/Billdesk.app
```
