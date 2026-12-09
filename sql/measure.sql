-- Runs the query in each plan_cache_mode for the current stage.
-- Needs the psql variable "stage".
\set ON_ERROR_STOP on
\pset footer off
\pset tuples_only on

DEALLOCATE ALL;

-- The query under test. Every input is a parameter, as an ORM sends it.
PREPARE unmatched(text, int, int[], interval, int) AS
SELECT id, entity_id, event_time, lat, lon
FROM events
WHERE entity_type = $1
	AND source_id = $2
	AND entity_id = ANY ($3)
	AND match_type IS NULL
	AND deleted_at IS NULL
	AND lat IS NOT NULL
	AND lon IS NOT NULL
	AND event_time >= now() - $4
ORDER BY event_time
LIMIT $5;

-- The same query with entity_type written as a literal. $1 is declared but not used.
PREPARE unmatched_literal(text, int, int[], interval, int) AS
SELECT id, entity_id, event_time, lat, lon
FROM events
WHERE entity_type = 'vehicle'
	AND source_id = $2
	AND entity_id = ANY ($3)
	AND match_type IS NULL
	AND deleted_at IS NULL
	AND lat IS NOT NULL
	AND lon IS NOT NULL
	AND event_time >= now() - $4
ORDER BY event_time
LIMIT $5;

SELECT * FROM measure(:'stage', 'unmatched', 'force_custom_plan', '600 entities', 600);
SELECT * FROM measure(:'stage', 'unmatched', 'force_generic_plan', '600 entities', 600);
SELECT * FROM measure(:'stage', 'unmatched_literal', 'force_generic_plan', '600 entities, literal type', 600);
SELECT * FROM measure(:'stage', 'unmatched', 'force_custom_plan', '30 entities', 30);
SELECT * FROM measure(:'stage', 'unmatched', 'force_generic_plan', '30 entities', 30);

-- What the default (auto) mode picks over 10 runs of a fresh statement:
-- 5 custom plans, then a generic plan if its estimated cost is not much
-- higher than the average custom plan's.
DEALLOCATE unmatched;
PREPARE unmatched(text, int, int[], interval, int) AS
SELECT id, entity_id, event_time, lat, lon
FROM events
WHERE entity_type = $1
	AND source_id = $2
	AND entity_id = ANY ($3)
	AND match_type IS NULL
	AND deleted_at IS NULL
	AND lat IS NOT NULL
	AND lon IS NOT NULL
	AND event_time >= now() - $4
ORDER BY event_time
LIMIT $5;

SET plan_cache_mode = auto;
\o /dev/null
SELECT format('EXECUTE unmatched(%L, 1, %L::int[], %L::interval, 5000)', 'vehicle',
	(SELECT array_agg(g ORDER BY g)::text FROM generate_series(1, 600) g), '48 hours')
FROM generate_series(1, 10) \gexec
\o
INSERT INTO auto_results
SELECT :'stage', generic_plans, custom_plans FROM pg_prepared_statements WHERE name = 'unmatched';
