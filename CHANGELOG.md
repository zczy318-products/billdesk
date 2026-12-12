# Billdesk Community Edition

## v0.5.0

This first community preview ships as [Apache 2.0](LICENSE) source. The Flutter app version is `0.5.0+11`. Downloadable installers and OCR model weights are outside this release.

### Try the invoice workflow

1. [Start the service](README.md#start-the-shared-service-from-source) with a disposable workspace and follow the [desktop quickstart](docs/quickstart.zh-CN.md).
2. Import a sample PDF and a scanned receipt. Review the extracted amounts, confirm the client and approve an invoice for Excel export.
3. Pair a phone to capture receipts for the same ledger. Administrators can restrict each member to selected companies.

### Desktop and integrations

- Choose Simplified Chinese or English, set the appearance and manage the workspace connection in Settings.
- Use local OCR for scanned invoices. Optional integrations include mailbox intake, AI-assisted field completion and CNY vendor bill drafts in Odoo.
- Use encrypted database snapshots for ledger recovery. Read [the privacy guide](PRIVACY.md) before enabling external services or copying workspace files.
- The desktop app can start its bundled service or connect to an existing one. The older browser workbench is available with `--legacy-web`.

### For contributors

See [Contributing](CONTRIBUTING.md) for development checks, [Security](SECURITY.md) for private reporting and [the publication guide](docs/source-publication.md) for source checks.
