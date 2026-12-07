module sequence

@[inline]
pub fn partition_point[T, K](values []T, key K, before fn (T, K) bool) int {
	mut start, mut end := 0, values.len
	for start < end {
		middle := start + (end - start) / 2
		value := values[middle]
		if before(value, key) {
			start = middle + 1
			continue
		}
		end = middle
	}
	return start
}

pub fn sort_unique[T](mut values []T) {
	for slot in 1 .. values.len {
		if values[slot - 1] < values[slot] { continue }
		values.sort()
		deduplicate(mut values)
		return
	}
}

pub fn deduplicate[T](mut values []T) {
	mut end := 0
	for slot, value in values {
		if end > 0 && value == values[end - 1] { continue }
		if end != slot { values[end] = value }
		end++
	}
	if end < values.len {
		values.delete_many(end, values.len - end)
	}
}

@[inline]
pub fn coalesce[T](mut parts []T, value T, join fn (T, T) (T, bool)) T {
	mut next := value
	for parts.len > 0 {
		combined, merged := join(parts[parts.len - 1], next)
		if !merged {
			break
		}
		parts[parts.len - 1] = T{}
		parts.delete_last()
		next = combined
	}
	return next
}

pub type SortedStrings = []string

pub fn (mut keys SortedStrings) load_keys[V](entries map[string]V) {
	if keys.len > 0 || entries.len == 0 { return }
	keys = SortedStrings(entries.keys())
	keys.sort()
}

pub fn (values SortedStrings) lower_bound(value string) int {
	return partition_point(values, value,
		fn (a string, b string) bool { return a < b })
}

pub fn (values SortedStrings) includes(value string) bool {
	slot := values.lower_bound(value)
	return slot < values.len && values[slot] == value
}

pub fn (values SortedStrings) prefixed(prefix string) []string {
	if prefix == '' { return values }
	tail := values[values.lower_bound(prefix)..]
	end := partition_point(tail, prefix,
		fn (name string, key string) bool { return name.starts_with(key) })
	return tail[..end]
}
