module sequence

fn test_deduplication_retains_only_adjacent_unique_values() {
	mut values := ['a', 'a', 'b', 'b', 'b', 'a']
	deduplicate(mut values)
	assert values == ['a', 'b', 'a']
	deduplicate(mut values)
	assert values == ['a', 'b', 'a']
	mut empty := []int{}
	deduplicate(mut empty)
	assert empty.len == 0
}

fn test_partition_boundaries_include_duplicates_and_missing_keys() {
	values := [-3, -3, 0, 2, 2, 2, 7]
	for key in -5 .. 10 {
		before := partition_point(values, key, fn (value int, at int) bool {
			return value < at
		})
		after := partition_point(values, key, fn (value int, at int) bool {
			return value <= at
		})
		assert before == values.filter(it < key).len
		assert after == values.filter(it <= key).len
	}
	empty := []int{}
	assert partition_point(empty, 0, fn (value int, key int) bool {
		return value < key
	}) == 0
}
