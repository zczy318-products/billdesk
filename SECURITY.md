# Reporting a security issue

Please keep suspected vulnerabilities private. This includes ways to read another member's invoices, bypass pairing, expose credentials or change a ledger without permission.

1. On the Billdesk GitHub repository, open **Security → Advisories**. If **Report a vulnerability** is available, use that private form.
2. If the button is missing, use a private contact only if the maintainers have verified and published it for this project. This document has no confirmed fallback address. If needed, ask in a public issue only how to reach the maintainers privately. Omit the affected feature, symptoms, attachments and reproduction steps. Wait for a verified private channel before sharing details.

Keep details out of public issues, pull requests, commits and discussions. A public fork or an unlisted paste can also disclose the problem.

## What to include privately

- The affected version or commit, operating system, client and service mode. Say whether this involved a local service, office HTTPS, the optional web interface or a paired phone.
- The permissions needed, expected and observed behavior, and who or what could be affected.
- Minimal steps using fictional documents and a disposable workspace you control. Include a sanitized excerpt only if needed.

Leave out real invoices and recognized text, customer details, hostnames, private paths, account identifiers, cookies, API keys, setup codes, invitation links and pairing QR codes. Never attach a workspace, browser profile, database, backup, private key or environment dump. See [where Billdesk stores sensitive data](PRIVACY.md).

## If data or credentials were exposed

Notify the workspace administrator privately. Restrict access to exposed copies and revoke affected sessions or device access. Rotate exposed credentials with the relevant provider and review who could access the ledger and its backups. Removing a post or restoring a ledger cannot invalidate credentials or recall files already copied. For a software defect, report the sanitized cause through the private channel above.
