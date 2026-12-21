# actions

Shared composite GitHub Actions, no workflows of its own: `ansible/run-playbook`, `common/{download-file,versioning}`, `docker/{build-and-push,common-tag,promote}`. Parent rules: `../AGENTS.md`.

Consumers reference `espresso-software/actions/<path>@main`, so a merge to `main` here changes every repo's next run (including deploys). No push/PR trigger here itself.

## ansible/run-playbook (`action.yml`, verified)
- Inputs: `playbook_path` (required), `inventory_path` (default `inventory/hosts.yml`), `with_vault` (`true`), `tags`, `debug_level` (`-v`), `hosts` (default `all`, passed as `-l`), `vars`.
- `hosts` defaults to `all`: callers must set it.
- `vars` is split on spaces, each piece becomes `-e`; values with spaces break.
- Inputs are interpolated straight into shell (injection risk). No check-mode input.
- Writes `.vault_password` from `VAULT_DECRYPT_TOKEN`; cleanup step has `if: steps.vault.conclusion == 'success'` (not `always()`), so a failed playbook leaves the file on the runner.

## Validate
No tests or lint config. `ansible` not installed locally. Review by reading consumers' `uses:` and inputs.
