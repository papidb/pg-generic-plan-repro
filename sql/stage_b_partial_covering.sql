-- Stage B: the same partial index, now covering (INCLUDE the selected columns).
-- The predicate still holds the literal 'vehicle'.
DROP INDEX IF EXISTS events_vehicle_unmatched_idx, events_vehicle_unmatched_covering_idx, events_unmatched_fifo_idx;

CREATE INDEX events_vehicle_unmatched_covering_idx ON events (source_id, entity_id, event_time)
	INCLUDE (id, lat, lon)
	WHERE entity_type = 'vehicle'
		AND deleted_at IS NULL
		AND match_type IS NULL
		AND lat IS NOT NULL
		AND lon IS NOT NULL;
