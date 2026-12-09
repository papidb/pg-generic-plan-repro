-- Stage C, "after": entity_type is a key column, not a literal in the predicate.
-- event_time comes right after the equality columns, so the index order is the ORDER BY order.
-- INCLUDE makes the scan index-only.
DROP INDEX IF EXISTS events_vehicle_unmatched_idx, events_vehicle_unmatched_covering_idx, events_unmatched_fifo_idx;

CREATE INDEX events_unmatched_fifo_idx ON events (entity_type, source_id, event_time)
	INCLUDE (id, entity_id, lat, lon)
	WHERE deleted_at IS NULL
		AND match_type IS NULL
		AND lat IS NOT NULL
		AND lon IS NOT NULL;
