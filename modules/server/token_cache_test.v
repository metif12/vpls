module server

import modules.testkit.tokens { SemanticTokens }
import modules.lsp { FileAnchor }
import modules.vfs { FileId }

fn test_token_cache_lru_hits_keep_ids_and_budget_reduction_discards_history() {
	mut cache := TokenCache{}
	sample := SemanticTokens.pack([u32(0), 0, 1, 0, 0])
	origin := FileAnchor{FileId(1), 1}
	first := cache.store(origin, sample)
	cost := cache.cache.cost
	cache.budget = 2 * cost
	cache.store(FileAnchor{FileId(2), 1}, sample)
	assert cache.lookup(FileId(1))?.result_id == first.result_id
	cache.store(FileAnchor{FileId(3), 1}, sample)
	assert FileId(1) in cache.entries
	assert FileId(2) !in cache.entries
	assert FileId(3) in cache.entries
	assert cache.lookup(FileId(1))?.revision == 1
	cache.budget = 0
	cache.evict(0)
	assert cache.entries.len == 0
	assert cache.cache.cost == 0
	cache.budget = cost
	next := cache.store(origin, sample)
	assert next.result_id != first.result_id
}

fn test_token_cache_charges_encoded_bytes_and_metadata_during_churn() {
	mut cache := TokenCache{ budget: 4096 }
	data := []u32{len: 10000, init: 1}
	cache.store(FileAnchor{FileId(0), 1}, SemanticTokens.pack(data))
	assert cache.entries.len == 0
	for revision in 1 .. 10000 {
		anchor := FileAnchor{FileId(revision), u64(revision)}
		cache.store(anchor, SemanticTokens.pack([]u32{}))
		assert cache.cache.cost <= uint(cache.budget)
		assert cache.entries.len < 100
	}
	cache.budget = 0
	cache.evict(0)
	assert cache.cache.cost == 0
	assert cache.entries.len == 0
}
