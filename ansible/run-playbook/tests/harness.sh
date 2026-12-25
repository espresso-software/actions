#!/usr/bin/env bash
# Offline harness for ansible/run-playbook. Extracts the composite step's
# `run:` script from action.yml and executes it with stubbed `ansible` and
# `ansible-playbook` binaries. Contacts no hosts and uses no real secrets.
# Usage: bash ansible/run-playbook/tests/harness.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/../action.yml"
work="$(mktemp -d "${TMPDIR:-/tmp}/run-playbook-harness.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
[ -n "$work" ] && [ -d "$work" ] || { echo "no work dir" >&2; exit 1; }
trap 'rm -rf "$work"' EXIT

python3 - "$action" "$work/step.sh" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
open(sys.argv[2], "w").write(doc["runs"]["steps"][0]["run"])
PY

mkdir -p "$work/bin" "$work/repo/inventory" "$work/runner_temp"
# Stub ansible: emulates `--list-hosts` for a fake inventory.
cat > "$work/bin/ansible" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_LOG.ansible"
target=""
for a in "$@"; do case "$a" in -*|*.yml|*/*) ;; *) target="$a";; esac; done
case "$target" in
  test-k3s) printf '  hosts (5):\n    test-mgr01vl\n';;
  test-mgr01vl) printf '  hosts (1):\n    test-mgr01vl\n';;
  # Always-refused names resolve here, so their rejection must come from the
  # action's denylist, not from an empty match.
  all|ungrouped|localhost|127.0.0.1|k3s|k3s_managers|k3s_workers|proxies|use-proxy|other-group)
    printf '  hosts (2):\n    a\n    b\n';;
  broken) echo "ERROR! boom" >&2; exit 4;;
  *) echo "[WARNING]: Could not match supplied host pattern" >&2; printf '  hosts (0):\n';;
esac
SH
# Stub ansible-playbook: records argv (one per line, NUL-safe enough here),
# records whether the vault file existed, optionally fails.
cat > "$work/bin/ansible-playbook" <<'SH'
#!/usr/bin/env bash
: > "$STUB_LOG"
for a in "$@"; do printf '<%s>\n' "$a" >> "$STUB_LOG"; done
prev=""; for a in "$@"; do
  if [ "$prev" = "--vault-password-file" ]; then
    echo "$a" > "$STUB_LOG.vaultpath"
    [ -f "$a" ] && echo present > "$STUB_LOG.vaultstate"
    stat -c %a "$a" > "$STUB_LOG.vaultmode"
  fi; prev="$a"; done
exit "${STUB_RC:-0}"
SH
chmod +x "$work/bin/"*
touch "$work/repo/inventory/hosts.yml" "$work/repo/inventory/bootstrap.yml" "$work/repo/site.yml"

pass=0; fail=0
export PWNED="$work/pwned"
run_case() { # name expect_rc [VAR=value ...]
  local name="$1" expect="$2"; shift 2
  rm -f "$work/log"*
  (
    cd "$work/repo" || exit 99
    export PATH="$work/bin:$PATH" STUB_LOG="$work/log" RUNNER_TEMP="$work/runner_temp"
    export RP_PLAYBOOK=site.yml RP_INVENTORY=inventory/hosts.yml RP_WITH_VAULT=true \
      RP_TAGS="" RP_DEBUG=-v RP_HOSTS=test-k3s RP_DENIED="" RP_VARS="" \
      VAULT_DECRYPT_TOKEN=fake-not-a-secret
    for kv in "$@"; do export "${kv?}"; done
    bash "$work/step.sh"
  ) > "$work/out" 2>&1
  local rc=$?
  local ok=1
  if [ "$expect" = 0 ]; then [ "$rc" -eq 0 ] || ok=0; else [ "$rc" -ne 0 ] || ok=0; fi
  # Vault file must never survive, on success or failure.
  if [ -n "$(ls -A "$work/runner_temp")" ] || [ -e "$work/repo/.vault_password" ]; then
    ok=0; echo "    vault file left behind"
  fi
  if [ $ok = 1 ]; then pass=$((pass+1)); echo "ok   $name (rc=$rc)"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc)"; sed 's/^/    /' "$work/out"; fi
  return 0
}
expect_arg() { # exact argv line expected in ansible-playbook log
  if grep -qxF -- "<$1>" "$work/log" 2>/dev/null; then pass=$((pass+1)); echo "ok   argv has <$1>"
  else fail=$((fail+1)); echo "FAIL argv missing <$1>"; cat "$work/log" 2>/dev/null | sed 's/^/    /'; fi
}
expect_not_run() {
  if [ ! -e "$work/log" ]; then pass=$((pass+1)); echo "ok   ansible-playbook not run"
  else fail=$((fail+1)); echo "FAIL ansible-playbook ran"; fi
}

echo "# accepted targets"
run_case "group test-k3s" 0
expect_arg "--limit"; expect_arg "test-k3s"; expect_arg "site.yml"
[ "$(cat "$work/log.vaultstate" 2>/dev/null)" = present ] && [ "$(cat "$work/log.vaultmode")" = 600 ] \
  && { pass=$((pass+1)); echo "ok   vault file present (0600) during run"; } \
  || { fail=$((fail+1)); echo "FAIL vault file not present/0600 during run"; }
run_case "host test-mgr01vl" 0 RP_HOSTS=test-mgr01vl
run_case "layered inventory" 0 RP_INVENTORY=inventory/bootstrap.yml
expect_arg "inventory/bootstrap.yml"
run_case "no vault" 0 RP_WITH_VAULT=false
if grep -q -- "--vault-password-file" "$work/log"; then fail=$((fail+1)); echo "FAIL vault arg with with_vault=false"; else pass=$((pass+1)); echo "ok   no vault arg"; fi

echo "# vars with spaces and quotes, one --extra-vars per line"
run_case "vars" 0 RP_VARS=$'k3s_version=v1.32.0+k3s1\nmsg="hello world" \n{"x": "it\'s; $(touch $PWNED)"}\n\n'
expect_arg 'k3s_version=v1.32.0+k3s1'
expect_arg 'msg="hello world" '
expect_arg '{"x": "it'"'"'s; $(touch $PWNED)"}'
[ "$(grep -c -- '<--extra-vars>' "$work/log")" = 3 ] && { pass=$((pass+1)); echo "ok   exactly 3 --extra-vars"; } || { fail=$((fail+1)); echo "FAIL extra-vars count"; }
[ ! -e $PWNED ] && { pass=$((pass+1)); echo "ok   no command injection"; } || { fail=$((fail+1)); echo "FAIL injection executed"; rm -f $PWNED; }
run_case "hosts injection attempt" 1 'RP_HOSTS=test-k3s;touch $PWNED'
expect_not_run

echo "# rejected targets"
for t in "" all ALL_NOPE ungrouped localhost 127.0.0.1 k3s k3s_managers k3s_workers proxies use-proxy \
         'test-*' 'test-k3s,game-k3s' 'test-k3s:game-k3s' '!game-k3s' 'test-k3s:&k3s' '~test.*' \
         '@limitfile' 'test k3s' 'nonexistent-group' broken; do
  run_case "reject '$t'" 1 "RP_HOSTS=$t"
  expect_not_run
done
run_case "extra denied target" 1 RP_HOSTS=test-k3s RP_DENIED="test-k3s"
expect_not_run
run_case "denied_targets second line honoured" 1 RP_HOSTS=test-k3s RP_DENIED=$'other-group\ntest-k3s'
expect_not_run
run_case "denied_targets CRLF honoured" 1 RP_HOSTS=test-k3s RP_DENIED=$'test-k3s\r\nother'
expect_not_run

echo "# workflow-command injection is escaped"
run_case "newline in hosts" 1 RP_HOSTS=$'test-k3s\n::warning::injected'
if grep -q '^::warning::injected' "$work/out"; then fail=$((fail+1)); echo "FAIL injected workflow command"; else pass=$((pass+1)); echo "ok   no injected workflow command"; fi
grep -q '%0A::warning::injected' "$work/out" && { pass=$((pass+1)); echo "ok   newline escaped as %0A"; } || { fail=$((fail+1)); echo "FAIL newline not escaped"; }

echo "# vars reach target resolution too"
run_case "vars passed to resolver" 0 RP_VARS=$'inv_flag=1'
grep -qxF -- 'inv_flag=1' "$work/log.ansible" && { pass=$((pass+1)); echo "ok   resolver got --extra-vars"; } || { fail=$((fail+1)); echo "FAIL resolver missing vars"; }

echo "# base inventory must exist"
mv "$work/repo/inventory/hosts.yml" "$work/repo/inventory/hosts.yml.bak"
run_case "missing base inventory" 1 RP_INVENTORY=inventory/bootstrap.yml
expect_not_run
mv "$work/repo/inventory/hosts.yml.bak" "$work/repo/inventory/hosts.yml"
run_case "bad tags" 1 'RP_TAGS=a b'
run_case "bad debug" 1 'RP_DEBUG=-v --check'
run_case "missing playbook" 1 RP_PLAYBOOK=nope.yml
run_case "missing layered inventory" 1 RP_INVENTORY=inventory/hosts.ini

echo "# cleanup on failure"
run_case "playbook fails" 1 STUB_RC=2
[ -n "$(cat "$work/log.vaultpath" 2>/dev/null)" ] && [ ! -e "$(cat "$work/log.vaultpath")" ] \
  && { pass=$((pass+1)); echo "ok   vault file removed after failure"; } \
  || { fail=$((fail+1)); echo "FAIL vault file after failure"; }

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
