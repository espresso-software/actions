# actions

Shared composite GitHub Actions, no workflows of its own: `ansible/run-playbook`, `common/{download-file,versioning}`, `docker/{build-and-push,common-tag,promote}`. Parent rules: `../AGENTS.md`.

Consumers reference `espresso-software/actions/<path>@main`, so a merge to `main` here changes every repo's next run (including deploys). No push/PR trigger here itself.

## ansible/run-playbook (`action.yml`)
- Inputs: `playbook_path` (required), `hosts` (**required**, no default), `inventory_path` (default `inventory/hosts.yml`, layered as a second `-i` when different), `with_vault` (`true`), `tags`, `debug_level` (`-v`), `vars`, `denied_targets` (extra refusals).
- `hosts` must be one plain host/group name that resolves (`ansible <hosts> --list-hosts`) to at least one host. Always refused: `all ungrouped localhost 127.0.0.1 k3s k3s_managers k3s_workers proxies use-proxy`, lists, patterns, wildcards.
- Inputs reach bash only via `env:` and are passed as array elements. Each non-empty `vars` line is one `--extra-vars` argument, passed to both target resolution and the playbook. `inventory/hosts.yml` must exist.
- The vault password goes to a `mktemp` file under `$RUNNER_TEMP` (0600), removed by an `EXIT` trap on every path. No check-mode input.

## Validate
`bash ansible/run-playbook/tests/harness.sh` (offline; stubs `ansible`/`ansible-playbook`). Review consumers' `uses:` and inputs too.
