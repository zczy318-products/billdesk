# Billdesk data and privacy

Local processing takes place on the device or computer running the relevant feature. When you connect to an office workspace, the service computer holds the shared ledger and receives your uploads. Check the workspace address before sending documents. Ask its administrator who can access the host, which integrations are enabled and how long copies are kept.

## What is stored

- **Workspace service.** A source run uses `data/` beside `serve.py`. The packaged desktop launcher defaults to `billdesk-workspace` in application support. `BILLDESK_DATA` overrides the location. Paths below use `data/` for the active service directory.
- **SQLite ledger.** The service stores original file contents and attachments, filenames, hashes, extracted text, invoice fields, tax IDs, company and classification records, review history and actor details. It also stores member and device records, integration settings, mail logs and Odoo submission records. Member passwords use salted scrypt hashes. Session, invitation and device tokens are hashed on the service. The live database and its journal files have no application-level encryption.
- **Service files.** The initial setup code is in `data/bootstrap.token` until setup completes. The phone listener uses `data/device.key` and `data/device.pem`. The intake folder can retain originals after import. The `data/aliyun-browser/` profile can retain signed-in browser state.
- **Desktop and browser.** The desktop stores session cookies by workspace origin in `billdesk-desktop/sessions.json` in application support. Language, appearance and workspace preferences are local. Browser pages use local storage for language and per-account appearance. Desktop appearance preferences are stored separately per account in the local application support directory. The web workbench uses a session cookie. Clipboard history, mail drafts and screenshots can contain invitation or pairing secrets.
- **Phone.** The app keeps files and SQLite records on the device, with separate storage for shared ledgers. The remembered connection includes the address, certificate fingerprint, device token and member information in local SQLite preferences. Revoking access cannot erase downloaded files or exports.

### Integration credentials

The service writes the AI endpoint and API key to `data/ai-assist.secret` as plaintext JSON and the IMAP password to `data/mail-intake.secret` as plaintext. Both `data/*.secret` files use mode `0600` on POSIX systems. This restricts file access to the owner but provides no encryption. Check access controls on the actual host, especially on Windows. Disabling a feature can leave its credential on disk.

The Odoo connector reads `BILLDESK_ODOO_*` from the service process environment, including the login and API key. Protect launch configuration, inherited environments and diagnostic output. Keep credentials out of the repository, app bundle and shell history.

Each mailbox has its own plaintext credential file. The first mailbox can use the original `data/mail-intake.secret` path. Additional credentials use `data/mail-intake-<id>.secret` with the same file permissions. Pausing automatic retrieval keeps the credential available for manual retrieval. Removing a configuration deletes its local credential file. Imported documents, sync positions and recent logs including mailbox addresses remain in the ledger. Restoring a ledger backup keeps current mailbox settings and credentials.

## When data moves

| Feature | Data and destination |
| --- | --- |
| Local recognition | The service reads supported files and runs PaddleOCR on the service host. The phone can recognize photos on device. [Model setup](setup_models.py) downloads detection and recognition weights. Installing dependencies also uses external package sources. |
| Shared access | The desktop API defaults to HTTP on `127.0.0.1:8876`. [The service](serve.py) also starts a separate HTTPS phone listener on loopback and the selected network address, normally port `8877`, even without office sharing. Office HTTPS is optional. Restrict network access to trusted devices. |
| Pairing and invitations | In shared mode the phone sends new captures and recognized fields to the workspace, retries pending uploads and fetches ledger changes. You can submit selected older local bills. Member invitations can open an email draft containing the address and activation link. Share links and QR codes only with the intended recipient. |
| Local model | Month searches send the query and calendar context to Ollama on the service host. Local review suggestions can send up to 8,000 characters of recognized text to that host's loopback Ollama endpoint. |
| Optional AI fill | When enabled and requested for blank fields, [AI fill](ai_assist.py) sends the requested field names, category choices and up to 12,000 characters of recognized text to the configured model endpoint. This can expose names, tax IDs and amounts even if only one field needs filling. The request uses text, without the original file. Testing the connection sends an authenticated test prompt. |
| Invoice mailbox | [Mail intake](mail_intake.py) connects over IMAP with TLS for tests, manual retrieval or enabled background polling. It can fetch whole messages to extract attachments. Logs can include sender, subject, message ID, filenames, results and errors. |
| Alibaba Cloud | A browser session on the service host contacts the signed-in console. Billdesk reads invoice lists and details and can store selected PDFs, billing allocations or a record with a screenshot. |
| Odoo | The Settings status check validates local configuration. Sending a draft contacts the configured Odoo server via XML-RPC with authentication, company and vendor lookups, invoice reference, date, description, amounts, account and tax data. Odoo keeps its own records. |
| Updates and exports | Local builds default to no update feed. With a configured feed and public key, checking and downloading can contact the feed and package hosts. Saved spreadsheets, shared files and files opened by other apps are separate copies. |

Review the destination and its retention rules before enabling a provider or submitting data. Company labels alone do not isolate records. Administrators can restrict entity access for members. Legacy phones without a linked member can have broad read access. Bind or revoke them in **Settings → Devices and sync**.

## Backup and recovery boundaries

[Ledger backups](ledger_backup.py) take a **full SQLite snapshot**, including account and integration tables. Creation and restore use temporary plaintext database files. Completed snapshots use AES-256-GCM under `data/backups/*.enc`. The required key is `data/.ledger-backup.key` on the same host. A copy of that directory tree can contain both the ciphertext and the key. Protect recovery keys separately from exported snapshots and preserve the original snapshot filenames.

While the service runs, it checks for a daily automatic snapshot and prunes automatic snapshots to the latest 14. Manual and pre-restore rollback snapshots are outside that limit. Check backup status and test recovery with disposable data.

**Restore is selective.** It replaces ledger tables including documents, attachments, history, clients, rules and mail cursor/log data. It does not roll back users, sessions, device tokens or Odoo submissions. Changes to workspace identity or Odoo source and audit records can block restore. Restore cannot undo actions at an external provider.

SQLite snapshots exclude separate files such as `*.secret`, TLS keys, the browser profile and pending intake files, as well as process environment variables and client storage. A full filesystem backup or the [macOS updater](mobile/lib/desktop/desktop_updater.dart)'s `.pre-update-*` directory copy can include the live database, plaintext secrets, keys and browser state together. These copies have no added ledger-snapshot encryption.

Use restricted accounts and encrypted storage. When removing data, account for device caches, exports, intake files, mailbox originals, provider records, snapshots, update copies and system backups separately. Coordinate shared-ledger retention and removal with the workspace administrator. Report suspected exposure through the [security reporting process](SECURITY.md).

## Optional invoice downloads and image checks

Each mailbox can opt into fetching invoice links by specifying exact trusted HTTPS hosts. With this enabled the service can read message bodies and contact those hosts, which can see the requested URL, time and service IP. Visiting a signed URL may consume it. A From filter only compares the address printed in the message. It does not verify the sender. Leave the hosts blank to disable requests. The downloader has no browser session and does not send IMAP passwords or cookies.

Vision comparison is separate from text completion. After you confirm the provider and model for an invoice, the workspace sends re-encoded images of the original pages to that provider. Visible names, tax IDs and other personal details are included. Results are shown for review without automatically changing the ledger. Only use a provider approved to process these documents.
