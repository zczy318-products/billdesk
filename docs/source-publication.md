# Publishing a Billdesk source candidate

Use a new, empty destination for each candidate. Do not push the private repository, mirror its refs, or reuse its `.git` directory. This procedure creates a source candidate for local review. It cannot establish ownership, audit prior revisions, or authorize a release.

## Review the file list

Edit [the manifest](../scripts/public-files.txt) by hand. List one exact UTF-8 project-relative filename per line, using `/` and the existing ASCII naming convention. Keep it sorted for review. Include the manifest itself, the publication tools, tests, licenses and notices. No comments, empty lines, directories, globs, duplicates, hidden local files, parent traversal or symlinks. Keep case unique across platforms. Remove obsolete entries when deleting files. A listed file can be untracked or modified locally. Review its actual contents before export. Unlisted paths are never discovered or copied by the exporter.

Keep `.git`, history dumps, internal handoffs, `docs/internal`, `docs/research`, `scripts/installers`, external design notes, local ledgers, backups, real documents, signing material and unlicensed resources out. Ignore rules only help with untracked files. They cannot protect already tracked content or erase earlier commits.

The candidate includes brand artwork, platform icons and fictional samples so the full application can be tested. Review origin, publication rights, metadata and privacy for these assets before sharing the archive. Replace any uncleared files and rebuild. Keep the Barlow font with its [OFL notice](../mobile/assets/fonts/OFL.txt). Reconcile the [project license](../LICENSE), notices, referenced assets, translations, service resources, source imports and tests against the exact candidate. New files from other work need individual approval and manifest entries.

## Check and export locally

Use Python 3.10+ with its standard library and `gitleaks` on `PATH` (tested with 8.30.1). Run from the project root. Neither command needs Git. Stop edits while taking the snapshot.

```sh
python3 scripts/public_source.py
python3 scripts/public_source.py --output /absolute/new.zip
```

The first command checks the listed working files. The second repeats the checks and writes the same scanned bytes with project files directly at the ZIP root. Supply an existing writable parent outside the source tree on a filesystem supporting hard links. The absolute `.zip` filename must be new. The final link publishes the completed file without overwriting another file. No upload, Git operations, application startup or ledger access is needed.

A failure returns a nonzero status. For local policy failures use the manifest and source line numbers where available. Inspect those files privately. The script runs `gitleaks dir --redact=100 --ignore-gitleaks-allow` on the isolated candidate with default rules and suppresses scanner output. Missing or failing scanners block publication. Check the installed tool and permissions first. Never paste unredacted findings, matching lines, file contents or raw scanner reports into issues or CI logs. Remove and rotate any exposed credentials and investigate prior copies separately.

Filename and content checks are heuristics. They cover common sensitive names, private home paths, key formats and credential assignments. Selected test credentials use fixture conventions. Encoded, split, short or unusual secrets can escape detection. Binary assets require separate review. Check addresses, identities, internal URLs, links, signing IDs, document metadata and licensing manually. A clean result does not certify the candidate.

## Validate the extracted candidate

```sh
review=$(mktemp -d)
unzip -q /absolute/new.zip -d "$review"
cd "$review"
python3 scripts/public_source.py
python3 -B -m unittest discover -s tests -p test_public_source.py
```

Compare the extracted files with the approved list. Check that imports and links resolve and run applicable project tests using synthetic data before publication. Follow the [release checklist](release-checklist.md). If approved, start a **new** repository in that reviewed directory with a fresh initial commit and no inherited history. Review author metadata and the target remote separately. Keep the original private.

## Git checks for the new repository

Git is needed for the index checks and tests. Restore executable permission on `.githooks/pre-commit` if the extractor dropped it. Stage reviewed files together with the corresponding manifest edits. Run these checks from the repository root.

```sh
python3 scripts/public_source.py --staged
python3 scripts/public_source.py --tracked
```

`--staged` uses the indexed manifest and the indexed bytes of changed non-deleted files. When the manifest changes, it rechecks all listed files. It blocks unlisted additions and changes, missing listed paths and unsafe staged file types. The script and hook themselves run from the working tree. Review changes to those controls separately. The hook is opt-in. After reviewing any existing hook configuration, a maintainer of the **new repository** can enable it with `git config --local core.hooksPath .githooks`. No command in the exporter changes Git configuration.

`--tracked` requires an exact match between the full index and the manifest, then scans every indexed file. The [GitHub workflow](../.github/workflows/security.yml) runs that check, the publication tests and a temporary export on pushes, pull requests and manual dispatch. It uses a read-only checkout, installs a pinned Gitleaks version via Go and publishes no artifacts. The private development tree can fail this check by design. CI runs after a push. Perform local review before sending anything to a remote. Require the security check in branch protection and review manifest, workflow and scanner changes before merging.
