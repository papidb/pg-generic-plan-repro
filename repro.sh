#!/usr/bin/env bash
# Reproduces the generic-plan problem with a partial index, on synthetic data.
# Needs only Docker. Usage: ./repro.sh   (ROWS=2000000 ./repro.sh for a quick run)
set -euo pipefail

ROWS="${ROWS:-10000000}"
IMAGE="${IMAGE:-postgres:18}"
NAME="${NAME:-generic-plan-repro}"
KEEP="${KEEP:-0}"

here="$(cd "$(dirname "$0")" && pwd)"
out="$here/results"
mkdir -p "$out"

psql() { docker exec -i -e PGOPTIONS="-c client_min_messages=warning" "$NAME" psql -U postgres -X -q -v ON_ERROR_STOP=1 "$@"; }

cleanup() { [ "$KEEP" = 1 ] || docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" -e POSTGRES_HOST_AUTH_METHOD=trust --shm-size=1g "$IMAGE" \
	-c shared_buffers=512MB -c jit=off >/dev/null

# The image starts a temporary server for init, then the real one; wait for the real one.
until docker logs "$NAME" 2>&1 | grep -q "PostgreSQL init process complete"; do sleep 1; done
until docker exec "$NAME" pg_isready -U postgres -q; do sleep 1; done

psql -c "SELECT version();" | tee "$out/version.txt"
echo "Loading $ROWS rows..."
psql -v rows="$ROWS" -f - <"$here/sql/01_setup.sql" | tee "$out/setup.txt"

for stage in a_partial b_partial_covering c_fifo; do
	echo "== stage $stage"
	psql -f - <"$here/sql/stage_$stage.sql"
	psql -v stage="$stage" -f - <"$here/sql/measure.sql" >"$out/plans_$stage.txt"
done

psql -f - <"$here/sql/summary.sql" | tee "$out/summary.txt"
echo "Plans: $out/plans_*.txt"
