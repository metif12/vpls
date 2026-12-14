module storage

struct CachedBytes {
	values []u8
}

fn (v &CachedBytes) cache_cost() uint {
	return uint(v.values.len) + 1
}

fn (v &CachedBytes) overhead(sizes &map[int]uint) ?uint {
	return sizes[v.values.len] or { none }
}

fn test_pin_and_mutation_keep_reclaimable_cost_and_recency_consistent() {
	mut cache := &Cache[CachedBytes]{}
	small := CachedBytes{[]u8{len: 512}}
	large := CachedBytes{[]u8{len: 1024}}
	mut first := cache.insert(small, .evictable)
	mut second := cache.insert(large, .evictable)
	assert cache.cost == 1538
	extra := {
		512:  uint(15)
		1024: uint(0)
	}
	assert cache.cutoff(528, &extra) == none
	assert voidptr(cache.cutoff(527, &extra)?) == voidptr(first)
	first.touch()
	assert voidptr(cache.cutoff(527, &extra)?) == voidptr(second)
	first.retain(.pinned)
	assert cache.cost == 1025
	assert voidptr(cache.oldest?) == voidptr(second)
	first.value = CachedBytes{[]u8{len: 2048}}
	first.changed()
	assert cache.cost == 1025
	first.retain(.evictable)
	assert cache.cost == 3074
	assert voidptr(cache.cutoff(3074, &extra)?) == voidptr(first)
	assert voidptr(cache.latest?) == voidptr(first)
	second.remove()
	first.remove()
	assert cache.cost == 0
	assert cache.oldest == none && cache.latest == none
	first.changed()
	first.retain(.evictable)
	first.touch()
	assert cache.cost == 0
	assert cache.oldest == none && cache.latest == none
}
