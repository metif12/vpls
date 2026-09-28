module resolve

@[noinit]
pub struct Entries[T] {
	values []T
}

@[noinit]
pub struct EntryIterator[T] {
	values []T
mut:
	index int
}

fn Entries.from[T](values []T) Entries[T] {
	return Entries[T]{values}
}

pub fn (e Entries[T]) len() int {
	return e.values.len
}

pub fn (e Entries[T]) [] (index int) T {
	return e.values[index]
}

pub fn (e Entries[T]) iter() EntryIterator[T] {
	return EntryIterator[T]{ values: e.values }
}

pub fn (mut e EntryIterator[T]) next() ?T {
	if e.index >= e.values.len {
		return none
	}
	value := e.values[e.index]
	e.index++
	return value
}
