module server

import modules.vfs { FileId }

fn test_token_cache_lru_hits_keep_ids_and_budget_reduction_discards_history() {
	mut cache := TokenCache{}
	first := cache.store(FileId(1), 1, [u32(0), 0, 1, 0, 0])
	cost := cache.bytes
	cache.budget = 2 * cost
	cache.store(FileId(2), 1, [u32(0), 0, 1, 0, 0])
	assert cache.current(FileId(1), 1)?.result_id == first.result_id
	cache.store(FileId(3), 1, [u32(0), 0, 1, 0, 0])
	assert FileId(1) in cache.entries
	assert FileId(2) !in cache.entries
	assert FileId(3) in cache.entries
	assert cache.current(FileId(1), 2) == none
	cache.budget = 0
	cache.evict(0)
	assert cache.entries.len == 0
	assert cache.bytes == 0
	cache.clear()
	cache.budget = cost
	next := cache.store(FileId(1), 1, [u32(0), 0, 1, 0, 0])
	assert next.result_id != first.result_id
}

fn test_token_cache_capacity_and_metadata_are_charged_during_long_churn() {
	mut cache := TokenCache{ budget: 4096 }
	mut data := []u32{cap: 10000}
	data << 1
	cache.store(FileId(0), 1, data)
	assert cache.entries.len == 0
	for revision in 1 .. 10000 {
		cache.store(FileId(revision), u64(revision), []u32{})
		assert cache.bytes <= cache.budget
		assert cache.entries.len < 100
	}
	cache.clear()
	assert cache.bytes == 0
	assert cache.entries.len == 0
}
