-- Synthetic event table. No real data: every value comes from generate_series and random().
-- Shape: append-only GPS events, a few entity types, most rows already matched,
-- the unmatched rows bunched in the last 7 days.
\set ON_ERROR_STOP on

DROP TABLE IF EXISTS events CASCADE;
DROP TABLE IF EXISTS results;
DROP TABLE IF EXISTS auto_results;

CREATE TABLE events (
	id          bigint      NOT NULL PRIMARY KEY,
	entity_type text        NOT NULL,
	source_id   int         NOT NULL,
	entity_id   int         NOT NULL,
	event_time  timestamptz NOT NULL,
	lat         real,
	lon         real,
	note        text,
	match_type  text,
	deleted_at  timestamptz
);

SELECT setseed(0.42);

INSERT INTO events (id, entity_type, source_id, entity_id, event_time, lat, lon, note, match_type, deleted_at)
SELECT g,
	CASE WHEN r_type < 0.85 THEN 'vehicle' WHEN r_type < 0.95 THEN 'device' ELSE 'driver' END,
	CASE WHEN r_src < 0.8 THEN 1 ELSE 2 END,
	1 + floor(random() * 600)::int,
	t,
	CASE WHEN r_gps < 0.01 THEN NULL ELSE 40 + random() END,
	CASE WHEN r_gps < 0.01 THEN NULL ELSE -75 - random() END,
	md5(g::text),
	CASE WHEN random() < CASE WHEN t >= now() - interval '7 days' THEN 0.085 ELSE 0.012 END THEN NULL ELSE 'matched' END,
	CASE WHEN random() < 0.005 THEN t + interval '1 hour' END
FROM (
	SELECT g,
		now() - interval '60 days' * (1 - g::float8 / :rows) AS t,
		random() AS r_type,
		random() AS r_src,
		random() AS r_gps
	FROM generate_series(1, :rows) AS g
) s;

-- The broad index for unmatched rows. It has no entity_type in it.
CREATE INDEX events_unmatched_idx ON events (entity_id, event_time)
	WHERE deleted_at IS NULL AND match_type IS NULL;

-- Sets the visibility map (needed for index-only scans) and the statistics.
VACUUM (ANALYZE) events;

CREATE TABLE results (
	stage       text,
	plan_mode   text,
	case_label  text,
	rows_out    bigint,
	shared_hit  bigint,
	shared_read bigint,
	exec_ms     numeric,
	total_cost  numeric,
	nodes       text,
	indexes     text
);

CREATE TABLE auto_results (
	stage         text,
	generic_plans bigint,
	custom_plans  bigint
);

-- Runs one EXECUTE of a prepared statement under one plan_cache_mode.
-- Returns the text plan, and saves the numbers from a second (JSON) run in "results".
CREATE OR REPLACE FUNCTION measure(p_stage text, p_stmt text, p_mode text, p_label text, p_n_entities int)
RETURNS SETOF text
LANGUAGE plpgsql AS $$
DECLARE
	ids  text := (SELECT array_agg(g ORDER BY g)::text FROM generate_series(1, p_n_entities) g);
	call text := format('EXECUTE %I(%L, 1, %L::int[], %L::interval, 5000)', p_stmt, 'vehicle', ids, '48 hours');
	line text;
	j    jsonb;
	p    jsonb;
BEGIN
	EXECUTE format('SET plan_cache_mode = %s', p_mode);
	RETURN NEXT format('-- stage %s | %s | %s', p_stage, p_mode, p_label);
	FOR line IN EXECUTE 'EXPLAIN (ANALYZE, BUFFERS) ' || call LOOP
		RETURN NEXT line;
	END LOOP;
	EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || call INTO j;
	p := j -> 0 -> 'Plan';
	INSERT INTO results
	VALUES (
		p_stage, p_mode, p_label,
		(p ->> 'Actual Rows')::numeric::bigint,
		(p ->> 'Shared Hit Blocks')::bigint,
		(p ->> 'Shared Read Blocks')::bigint,
		round((j -> 0 ->> 'Execution Time')::numeric, 2),
		(p ->> 'Total Cost')::numeric,
		(SELECT string_agg(DISTINCT n #>> '{}', ', ') FROM jsonb_path_query(p, 'strict $.**."Node Type"') n),
		(SELECT string_agg(DISTINCT n #>> '{}', ', ') FROM jsonb_path_query(p, 'strict $.**."Index Name"') n)
	);
END $$;

SELECT count(*) AS rows_loaded,
	pg_size_pretty(pg_relation_size('events')) AS heap_size,
	count(*) FILTER (WHERE entity_type = 'vehicle' AND source_id = 1 AND match_type IS NULL AND deleted_at IS NULL
		AND lat IS NOT NULL AND event_time >= now() - interval '48 hours') AS unmatched_vehicle_rows_48h
FROM events;
