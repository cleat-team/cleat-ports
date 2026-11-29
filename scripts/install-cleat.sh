#!/usr/bin/env bash
# Install the cleat toolchain at a given ref into ./bin.
#
# A ref, not a published version: ports need to run against cleat's development
# branch nightly, and `go install pkg@develop` does not resolve branch names.
# So this clones at the ref and builds from source, which also means the version
# under test is a commit SHA we can put in a bug report.
set -euo pipefail

REF="${1:?usage: install-cleat.sh <ref>}"
REPO="${CLEAT_REPO:-github.com/cleat-team/cleat}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT/bin"
SRC="$ROOT/.cleat-src"

mkdir -p "$BIN"
rm -rf "$SRC"
git clone --quiet --depth 1 --branch "$REF" "https://$REPO.git" "$SRC" 2>/dev/null \
  || { # not a branch or tag — try a bare clone and checkout, for a commit SHA
       git clone --quiet "https://$REPO.git" "$SRC"
       git -C "$SRC" checkout --quiet "$REF"; }

SHA="$(git -C "$SRC" rev-parse HEAD)"
echo "cleat ref=$REF sha=$SHA"

# The wasmtime library every build below needs. From the cleat release that carries
# scripts/wasmtime-archive.sh, a checkout links a prepared copy of the official,
# digest-checked wasmtime release (go.work replaces the wasmtime-go module with
# .wasmtime/wasmtime-go), and a go command that imports wasmtime fails until that
# directory exists, EVEN WITH CGO_ENABLED=0 (go loads the module to resolve the import before the
# build tag removes it). So it is prepared here, in the clone, before the first build, which is the
# CLI: building the CLI first failed with "reading .wasmtime/wasmtime-go/go.mod" when this ran later.
#
# A ref that predates the script has no such directory and links the library the
# wasmtime-go module ships, as it always did; that is said out loud. A script that
# exists and fails is NOT that case: set -e stops the install, and the script's own
# exit 2 (could not look: no network, no xz, no objcopy) says so.
#
# Preparing the library does not mean the worker links it: a ref can carry the script
# without the go.work line that uses it, and then the worker links the module's own
# library whatever was prepared. So what bin/.cleat-build records is read back from
# the built worker, below, not from what this step did.
if [ -f "$SRC/scripts/wasmtime-archive.sh" ]; then
  bash "$SRC/scripts/wasmtime-archive.sh" prepare
else
  echo "install-cleat: $REF has no scripts/wasmtime-archive.sh; linking the wasmtime library the wasmtime-go module ships"
fi

( cd "$SRC" && CGO_ENABLED=0 go build -o "$BIN/cleat" ./cmd/cleat )

# cleat-worker as well as cleat. The CLI has no `worker` subcommand -- the
# engine is a separate binary -- so a port that actually executes a workflow,
# rather than just checking the toolchain is present, needs this one too.
#
# CGO_ENABLED=1 here, unlike the CLI above, and it is not optional: wasmtime is
# the only WASM backend cleat has and it is behind `//go:build cgo`. Built with
# CGO_ENABLED=0 the worker starts, migrates, serves nothing, and dies with
#   wasmtime backend failed to initialize; ... requires CGO
# Core's own CI carries the same warning against CGO_ENABLED=0 for vet -- the
# build tag takes backend_wasmtime.go out of ./engine/ entirely, so what you
# analysed, or here linked, is not what ships.
( cd "$SRC" && CGO_ENABLED=1 go build -o "$BIN/cleat-worker" ./cmd/cleat-worker )

# The wasmtime release the worker actually links, read from its own symbol table: a few of
# the library's exported symbols carry the release in their names (..._48_0_10). `go tool nm`
# rather than nm, which a runner may not have. This worker is built WITHOUT -s, so the symbol
# table is there (measured on macOS arm64 and linux/arm64); a binary stripped with -s has no
# symbol table on ELF and go tool nm fails with "no symbol section", which is "unreadable"
# below and not a guess. The `|| true` matters under set -euo pipefail: without it a failing
# go tool nm ends the install silently, before bin/.cleat-build is written (cleat-ports#280).
WASMTIME="$({ go tool nm "$BIN/cleat-worker" 2>/dev/null || true; } \
  | sed -nE 's/.*[[:space:]]_?wasmtime_[a-z0-9_]*_([0-9]+)_([0-9]+)_([0-9]+)$/\1.\2.\3/p' | sort -u | paste -sd, -)"
WASMTIME="${WASMTIME:-unreadable}"
echo "wasmtime linked into cleat-worker: $WASMTIME"

# deploy-workflow, because `cleat deploy` is PostgreSQL-only and says so:
# cmd/cleat/db.go routes every DB-touching subcommand through openPostgresDB,
# which REFUSES a MySQL or SQL Server DSN by design rather than handing it to
# lib/pq. Its own comment names cmd/deploy-workflow as the one multi-dialect
# entry point, covering deploy and nothing else.
#
# So the ports use this binary for deployment on every dialect, not only the
# two that need it. One path that works everywhere beats a conditional that is
# exercised on one dialect and assumed on the others.
( cd "$SRC" && CGO_ENABLED=0 go build -o "$BIN/deploy-workflow" ./cmd/deploy-workflow )

# cleatctl, for `egress-allow`. The tenant half of cleat#1565's egress policy is
# per-tenant rows in admin.tenant_egress_allow, and cleatctl is the only thing
# that writes them -- there is no worker flag, because a tenant's list is a
# tenant's, not a deployment's. scripts/worker.sh needs it to put the fixture
# host on this suite's tenant list. cleat-ports#243.
( cd "$SRC" && CGO_ENABLED=0 go build -o "$BIN/cleatctl" ./cmd/cleatctl )

# Recorded so a failing run can name the exact commit under test rather than a
# branch name that has moved on by the time anyone reads the log.
printf 'ref=%s\nsha=%s\nwasmtime=%s\n' "$REF" "$SHA" "$WASMTIME" > "$ROOT/bin/.cleat-build"
"$BIN/cleat" version || true
