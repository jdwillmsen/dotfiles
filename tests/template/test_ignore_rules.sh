#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091  # dynamic path resolved at runtime; harness lives at tests/lib.sh
. "$here/tests/lib.sh"

fail() {
    echo "FAIL: $1"
    exit 1
}
cfg="$(chez_init personal)"
dest="$(chez_sandbox)"
# Asks chezmoi which scripts it would run, not what the ignore file says: an
# entry can render perfectly and still match nothing.
scripts() { chezmoi managed --include=scripts --source "$CHEZ_SRC" --config "$1" --destination "$dest"; }
runs() { grep -qx -- "$2" <<<"$1"; }

# The download-heavy installers must be *ignored* under CI, not merely
# self-skipped: chezmoi records a run_once script as executed whenever it exits
# 0, and a script that exits 0 to say "CI detected — skipping" is recorded just
# the same. A machine that ever applied with CI set would then never install
# the toolchain again. Ignoring them leaves no state behind to block a later
# real apply.
on="$(chez_init personal true)"
ci="$(CI=1 scripts "$on")"
real="$(env -u CI chezmoi managed --include=scripts --source "$CHEZ_SRC" --config "$on" --destination "$dest")"
for s in 29-install-claude-code.sh 46-install-cloud-clis.sh 47-install-go.sh 49-install-dev-tools.sh; do
    runs "$ci" "$s" && fail "$s is not ignored under CI"
    runs "$real" "$s" || fail "$s must still run on a real, opted-in machine"
done

# The dev tooling catalog installs a Docker daemon and a cluster CLI, so it is
# opt-in per machine: off unless the prompt was answered true.
unset CI
runs "$(scripts "$cfg")" 49-install-dev-tools.sh && fail "49 must be off unless opted in"

# A machine initialised before this prompt existed has no such key in its
# persisted config. The rule reads it with `get` for exactly that reason: a
# bare reference is a hard template error there, which would break every apply
# on every older machine rather than leaving the catalog off.
legacy="$(mktemp -d)/chezmoi.toml"
grep -v installDevTooling "$cfg" > "$legacy"
out="$(scripts "$legacy")" || fail "ignore rules must render on a config predating the prompt"
runs "$out" 49-install-dev-tools.sh &&
    fail "a config without the key must leave the catalog off"

# The script's own guard reads the value the same defensive way, for the same
# reason: it is the guard that actually stops the install (see tests/scripts/
# test_toolchain_scripts.sh), not the ignore rule above, so it has to survive
# a legacy config too rather than hard-erroring the whole apply.
script_out="$(
    chez_render "$legacy" "$here/home/run_once_49-install-dev-tools.sh.tmpl"
)" || fail "dev tooling script must render on a config predating the prompt"
echo "$script_out" | grep -q 'installDevTooling is off — skipping' ||
    fail "a config without the key must leave the dev tooling script off"

# The ephemeral rules are independent of CI and must not have been folded in.
out="$(scripts "$(chez_init ephemeral)")"
for s in 10-install-tpm.sh 46-install-cloud-clis.sh; do
    runs "$out" "$s" && fail "ephemeral machines must still skip $s"
done
runs "$out" 47-install-go.sh ||
    fail "ephemeral machines still render a statusline and need Go"

echo "PASS"
