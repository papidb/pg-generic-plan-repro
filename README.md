# Generic plans and partial indexes: a repro

A query that sends every value as a parameter (`entity_type = $1`) cannot use a partial index
whose predicate holds that value as a literal (`WHERE entity_type = 'vehicle'`) when Postgres runs
it with a generic plan. This repo reproduces that on synthetic data, measures the cost in buffers,
and shows an index that works for both plan types.

All data comes from `generate_series` and `random()` with a fixed seed. Nothing comes from a real system.

## Run it

Needs Docker. Takes about 30 seconds.

```sh
./repro.sh                  # 10M rows, postgres:18
ROWS=2000000 ./repro.sh     # smaller and faster
KEEP=1 ./repro.sh           # keep the container to explore: docker exec -it generic-plan-repro psql -U postgres
```

Output goes to `results/`: `summary.txt` (the table below) and `plans_<stage>.txt` (every
`EXPLAIN (ANALYZE, BUFFERS)` plan in full).

## The setup

`events`: 10M rows (1.2 GB heap), append-only GPS events over 60 days.

- `entity_type`: 85% `vehicle`, 10% `device`, 5% `driver`
- `source_id`: 80% `1`, 20% `2`; `entity_id`: 1 to 600
- `match_type` is NULL (unmatched) for 8.5% of the last 7 days and 1.2% of older rows
- 1% of rows have no `lat`/`lon`; 0.5% are soft-deleted

The query, as an ORM sends it (from `sql/measure.sql`):

```sql
PREPARE unmatched(text, int, int[], interval, int) AS
SELECT id, entity_id, event_time, lat, lon
FROM events
WHERE entity_type = $1 AND source_id = $2 AND entity_id = ANY ($3)
  AND match_type IS NULL AND deleted_at IS NULL
  AND lat IS NOT NULL AND lon IS NOT NULL
  AND event_time >= now() - $4
ORDER BY event_time
LIMIT $5;

EXECUTE unmatched('vehicle', 1, '{1,...,600}', '48 hours', 5000);
```

For `source_id = 1`, 18,950 rows match in the 48-hour window, so `LIMIT 5000` matters.

The table always has a broad index for unmatched rows, `events_unmatched_idx (entity_id, event_time) WHERE deleted_at IS NULL AND match_type IS NULL`.
Each stage adds one more index:

| Stage | Index |
|---|---|
| A, partial | `(source_id, entity_id, event_time) WHERE entity_type = 'vehicle' AND deleted_at IS NULL AND match_type IS NULL AND lat IS NOT NULL AND lon IS NOT NULL` |
| B, partial covering | A plus `INCLUDE (id, lat, lon)` |
| C, fifo | `(entity_type, source_id, event_time) INCLUDE (id, entity_id, lat, lon) WHERE deleted_at IS NULL AND match_type IS NULL AND lat IS NOT NULL AND lon IS NOT NULL` |

Each stage runs the query with `plan_cache_mode = force_custom_plan` and `force_generic_plan`, for 600
entities and for 30. It also runs a copy of the statement with `entity_type = 'vehicle'` written
as a literal, and 10 executions of a fresh statement in the default `auto` mode.

## Results

PostgreSQL 18.6. Buffers are shared hit + shared read for one execution, in 8 kB pages. The buffer
counts were the same on two full runs. Times are warm-cache laptop times and are not useful for comparison.

**600 entities (18,950 matching rows, 5,000 returned):**

| Stage | Custom plan | Generic plan | Generic plan, literal `'vehicle'` |
|---|---|---|---|
| A, partial | 19,432 (partial index, sort 18,950 rows) | 6,354 (broad index, bitmap heap scan, sort) | 19,432 (partial index) |
| B, partial covering | 1,482 (index-only, sort) | 6,354 (broad index, bitmap heap scan, sort) | 1,482 (index-only, sort) |
| C, fifo | **45** (index-only, no sort) | **45** (index-only, no sort) | 45 |

**30 entities (917 matching rows):**

| Stage | Custom plan | Generic plan |
|---|---|---|
| A, partial | 949 | 1,228 |
| B, partial covering | 79 | 1,228 |
| C, fifo | 159 | 159 |

**Default `auto` mode, 10 executions (600 entities):**

| Stage | Generic plans | Custom plans |
|---|---|---|
| A, partial | 5 | 5 |
| B, partial covering | 0 | 10 |
| C, fifo | 5 | 5 |

## What the numbers show

1. **The generic plan never uses the partial index** (stages A and B). With the value as a
   literal, it does. The PostgreSQL docs give the reason: the planner matches a partial index
   predicate at planning time, and "parameterized query clauses do not work with a partial index"
   ([11.8 Partial Indexes](https://www.postgresql.org/docs/current/indexes-partial.html)).
2. **Losing the partial index is not always the expensive part.** In stage A the generic plan
   reads fewer buffers than the custom plan (6,354 against 19,432). Both plans read all 18,950
   matching rows and sort them before the `LIMIT`. The custom plan's index scan goes back to the
   heap once per row. The bitmap heap scan reads each heap page once. The cost comes from the index
   shape, not from the plan type.
3. **Once the partial index is good, losing it costs a lot.** With the covering partial index
   (stage B), the generic plan reads 4.3 times more buffers for 600 entities and 15.5 times more
   for 30.
4. **The default mode can choose the generic plan by itself.** In stage A, after five custom
   plans, `auto` switched to the generic plan. The generic plan estimates 185 rows (the real number
   is 18,950), so its estimated cost (4,323) is below the average custom cost (10,077). Any named
   prepared statement that a connection runs more than five times can get there, with no
   setting changed. See the Notes in
   [PREPARE](https://www.postgresql.org/docs/current/sql-prepare.html).
5. **One index fixes both problems (stage C).**
   - `entity_type` is a key column, so a generic plan can use it for any value.
   - `event_time` comes right after the equality columns, so the index returns rows in
     `ORDER BY` order. The scan stops at the `LIMIT`, and there is no sort.
   - `INCLUDE` makes the scan index-only.

   The result is 45 buffers in both plan types. That is 432 times fewer than stage A with a
   custom plan, and 141 times fewer than with a generic plan.

## Notes

- An index-only scan needs a current visibility map. The script runs `VACUUM` after the load.
  On a table with many recent writes, the same plan will do some heap fetches.
- Unnamed statements (the default of most drivers on the extended protocol) are planned with
  their values at Bind time, so they get custom plans. Generic plans come from named statements:
  SQL `PREPARE`, drivers that switch to named server-side statements, a pooler that caches prepared
  statements, or `plan_cache_mode = force_generic_plan`.
- `EXPLAIN (GENERIC_PLAN)` (PostgreSQL 16 and later) shows the generic plan of a parameterized
  query without values, which is a quick way to check a query for this problem.

## Files

| File | What it does |
|---|---|
| `repro.sh` | Starts Postgres in Docker, loads the data, runs each stage, prints the summary |
| `sql/01_setup.sql` | Table, data, broad index, `VACUUM (ANALYZE)`, the `measure()` helper |
| `sql/stage_*.sql` | The index for each stage |
| `sql/measure.sql` | The prepared statements and the measurements for one stage |
| `sql/summary.sql` | The summary table |
