module hir

@[noinit]
pub struct LocalMap[T] {
mut:
	ids    []LocalId
	values []T
}

fn (mut m LocalMap[T]) insert(id LocalId, value T) {
	m.ids << id
	m.values << value
}

pub fn (m &LocalMap[T]) get(id LocalId) ?T {
	mut start := 0
	mut end := m.ids.len
	for start < end {
		middle := start + (end - start) / 2
		past := m.ids[middle] < id
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == m.ids.len {
		return none
	}
	return if m.ids[start] == id { m.values[start] } else { none }
}
