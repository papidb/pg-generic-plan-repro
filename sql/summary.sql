\pset footer off
\echo
\echo 'Buffers = shared hit + shared read for one EXECUTE (8 kB pages).'
SELECT stage,
	case_label AS "case",
	replace(plan_mode, '_plan', '') AS plan_mode,
	shared_hit + shared_read AS buffers,
	pg_size_pretty((shared_hit + shared_read) * 8192) AS bytes,
	rows_out AS "rows",
	exec_ms,
	total_cost AS est_cost,
	coalesce(indexes, '-') AS index_used,
	nodes
FROM results
ORDER BY stage, case_label DESC, plan_mode;

\echo
\echo 'plan_cache_mode = auto, 10 runs of the 600-entity case:'
SELECT stage, generic_plans, custom_plans FROM auto_results ORDER BY stage;
