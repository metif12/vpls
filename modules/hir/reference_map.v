module hir

@[noinit]
pub struct ReferenceMap[T] {
mut:
	values []?T @[required]
}

pub fn ReferenceMap.new[T](body &Body) ReferenceMap[T] {
	return hir.ReferenceMap[T]{
		values: []?T{len: body.references.len, init: none}
	}
}

pub fn (m &ReferenceMap[T]) get(id ReferenceId) ?T {
	return m.values[id.index]
}

pub fn (mut m ReferenceMap[T]) set(id ReferenceId, value T) {
	m.values[id.index] = value
}
