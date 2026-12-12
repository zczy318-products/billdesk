# Contributing to Billdesk

For suspected vulnerabilities, use the [private reporting instructions](SECURITY.md). Keep security details out of public issues and pull requests.

## Reproduce a problem safely

Describe the workflow, expected result, actual result, version or commit, operating system, interface language and client. Mention whether the service is local or shared and whether the optional web workbench is enabled. Include the smallest example that reproduces the problem.

Use fictional records or the sample bills in `mobile/assets/samples/` when available. Check screenshots, file metadata, hidden spreadsheet cells, OCR text and logs for identifying information. Omit personal paths, internal addresses, signing identities, tokens, links containing invitations, QR codes and credentials. Never upload a live ledger, browser profile, backup or environment dump. See [Data and privacy](PRIVACY.md).

## Make and test a change

1. Start a short-lived branch from `main`. Keep the change focused and add a regression test where practical.
2. Follow the [source setup](README.md#start-the-shared-service-from-source) for the parts you need. Use a fresh, private `BILLDESK_DATA` directory and unused ports. Check the desktop target before launch because it can reuse an existing service. Keep real provider credentials out of the test environment. Use local fixtures or mocks for mail, browser, AI and Odoo workflows.
3. Run the relevant [development checks](README.md#development-checks). From the repository root, use `.venv/bin/python -m unittest discover -s tests` for Python and `node --test tests/*.test.mjs` for browser scripts. In `mobile/`, use `flutter pub get`, `flutter analyze` and `flutter test`. Report skipped tests and platform or browser prerequisites.
4. For interface changes, check Simplified Chinese and English, including persisted settings and layout. Update the applicable Flutter strings (`mobile/assets/i18n/`), service and invitation resources (`resources/`) or web messages (`static/messages.json`). Keep original document text and export formats intact when translating labels.
5. For changes to access, sync or storage, check the relevant roles, paired devices and recovery paths using disposable data. Document new storage locations, outgoing requests, migration effects and any data that survives deletion or restore.

## Open a pull request

Target `main`. Explain the affected workflow, how to reproduce or exercise it, and which checks ran on which platforms. Include only sanitized evidence. Review the full diff and newly added files for accidental data, generated builds, credentials and unrelated edits.

Contribute only material you have the right to submit. Billdesk uses the [Apache License 2.0](LICENSE). Section 5 covers contributions intentionally submitted for inclusion. For third-party code, assets, models or dependencies, identify the upstream source, version, license, modifications and redistribution requirements. Preserve notices and update [third-party notices](THIRD_PARTY_NOTICES.md) where applicable.

If you add, move or remove a file intended for publication, update the [public file list](scripts/public-files.txt) and check the exported tree. See the [source publication guide](docs/source-publication.md) and [release checklist](docs/release-checklist.md).
