#!/usr/bin/env bash
# Run a single port: setup, then test, against the cleat toolchain in ./bin.
set -euo pipefail

PORT="${1:?usage: run-port.sh <port-name>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIR="$ROOT/ports/$PORT"

[ -d "$DIR" ] || { echo "no such port: $PORT" >&2; exit 2; }
[ -x "$ROOT/bin/cleat" ] || { echo "cleat not installed — run: make install-cleat" >&2; exit 2; }

export PATH="$ROOT/bin:$PATH"
# Defaults live in scripts/env.sh so the DSN and the compose port cannot drift
# apart again. CI overrides CLEAT_PORTS_PG_PORT because its service binds 5432.
# shellcheck source=scripts/env.sh
. "$ROOT/scripts/env.sh"

mkdir -p "$CLEAT_PORTS_RESULTS_DIR"
LOG="$CLEAT_PORTS_RESULTS_DIR/$PORT.log"

# One worker, shared by every port in this run. `ensure` is idempotent, so the
# first port starts it and the rest reuse it. Teardown is the Makefile's job
# (it traps), not this script's -- stopping here would give each port its own
# worker, which is what we are deliberately not doing.
"$ROOT/scripts/worker.sh" ensure
CLEAT_PORTS_API="$("$ROOT/scripts/worker.sh" url)"
CLEAT_PORTS_API_KEY="$(cat "$CLEAT_PORTS_RESULTS_DIR/api-key.$CLEAT_PORTS_DIALECT")"
export CLEAT_PORTS_API CLEAT_PORTS_API_KEY

# The operator credential, for the worker-level admin routes a tenant key is
# refused on (cleat#5297): durabletask-go's purge test drives
# POST /api/admin/retention/sweep, which sweeps every tenant's completed runs
# and so takes an operator key, not the tenant key above. worker.sh minted it
# through cleatctl during ensure.
CLEAT_PORTS_OPERATOR_KEY="$(cat "$CLEAT_PORTS_RESULTS_DIR/operator-key.$CLEAT_PORTS_DIALECT")"
export CLEAT_PORTS_OPERATOR_KEY

# The second tenant, when there is one. Exported only if worker.sh actually
# provisioned it -- it is PostgreSQL-only (auth.CreateTenant refuses the other
# two dialects), so on MySQL and SQL Server these stay unset and the tests that
# need them skip. Unset rather than empty on purpose: a test that reads an
# empty string would authenticate as nobody and get a 401, which names
# authentication -- the one thing that would not be wrong.
if [ -s "$CLEAT_PORTS_RESULTS_DIR/api-key-b.$CLEAT_PORTS_DIALECT" ]; then
  CLEAT_PORTS_API_KEY_B="$(cat "$CLEAT_PORTS_RESULTS_DIR/api-key-b.$CLEAT_PORTS_DIALECT")"
  CLEAT_PORTS_TENANT_B="$(cat "$CLEAT_PORTS_RESULTS_DIR/tenant-b.$CLEAT_PORTS_DIALECT")"
  export CLEAT_PORTS_API_KEY_B CLEAT_PORTS_TENANT_B
fi

echo "--- $PORT: $(cat "$ROOT/bin/.cleat-build" 2>/dev/null | tr '\n' ' ')"
set +e
( make -C "$DIR" setup && make -C "$DIR" test ) 2>&1 | tee "$LOG"
rc=${PIPESTATUS[0]}
set -e

if [ "$rc" -ne 0 ]; then
  echo "--- $PORT: FAIL (rc=$rc), log at $CLEAT_PORTS_RESULTS_DIR/$PORT.log" >&2
else
  echo "--- $PORT: pass"
fi
exit "$rc"
