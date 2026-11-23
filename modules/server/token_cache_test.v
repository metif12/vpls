module server

import modules.testkit.tokens
import modules.vfs { FileId }

fn test_token_cache_lru_hits_keep_ids_and_budget_reduction_discards_history() {
	mut cache := TokenCache{}
	sample := tokens.data([u32(0), 0, 1, 0, 0])
	first := cache.store(FileId(1), 1, sample)
	cost := cache.cache.cost
	cache.budget = 2 * cost
	cache.store(FileId(2), 1, sample)
	assert cache.current(FileId(1), 1)?.result_id == first.result_id
	cache.store(FileId(3), 1, sample)
	assert FileId(1) in cache.entries
	assert FileId(2) !in cache.entries
	assert FileId(3) in cache.entries
	assert cache.current(FileId(1), 2) == none
	cache.budget = 0
	cache.evict(0)
	assert cache.entries.len == 0
	assert cache.cache.cost == 0
	cache.budget = cost
	next := cache.store(FileId(1), 1, sample)
	assert next.result_id != first.result_id
}

fn test_token_cache_charges_encoded_bytes_and_metadata_during_churn() {
	mut cache := TokenCache{ budget: 4096 }
	data := []u32{len: 10000, init: 1}
	cache.store(FileId(0), 1, tokens.data(data))
	assert cache.entries.len == 0
	for revision in 1 .. 10000 {
		cache.store(FileId(revision), u64(revision), tokens.data([]u32{}))
		assert cache.cache.cost <= uint(cache.budget)
		assert cache.entries.len < 100
	}
	cache.budget = 0
	cache.evict(0)
	assert cache.cache.cost == 0
	assert cache.entries.len == 0
}
