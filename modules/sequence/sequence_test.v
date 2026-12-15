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

struct Shared {
	id int
}

struct Segment {
	source &Shared
	width  int
}

fn (part Segment) join(next Segment) ?Segment {
	if voidptr(part.source) != voidptr(next.source) { return none }
	return Segment{part.source, part.width + next.width}
}

fn test_coalesce_merges_parts_with_reference_fields() {
	shared := &Shared{1}
	mut parts := []Segment{}
	parts << Segment{shared, 1}
	parts << Segment{shared, 2}
	merged := coalesce(mut parts, Segment{shared, 3})
	assert parts.len == 0
	assert merged.width == 6
	assert voidptr(merged.source) == voidptr(shared)
}

fn test_coalesce_stops_at_unjoinable_tail() {
	left := &Shared{1}
	right := &Shared{2}
	mut parts := []Segment{}
	parts << Segment{right, 5}
	merged := coalesce(mut parts, Segment{left, 6})
	assert parts.len == 1
	assert merged.width == 6
	assert voidptr(merged.source) == voidptr(left)
}
