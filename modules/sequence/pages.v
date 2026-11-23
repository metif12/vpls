module sequence

const page_size = 16

struct Page[T] {
	values []T
}

pub struct Pages[T] {
	blocks []Page[T]
pub:
	len int
}

pub fn Pages.from[T](values []T) Pages[T] {
	count := (values.len + page_size - 1) / page_size
	mut blocks := []Page[T]{cap: count}
	for offset := 0; offset < values.len; offset += page_size {
		end := int_min(offset + page_size, values.len)
		blocks << Page[T]{values[offset..end].clone()}
	}
	return Pages[T]{blocks, values.len}
}

pub fn (p &Pages[T]) at(index int) T {
	assert index >= 0 && index < p.len
	return p.blocks[index / page_size].values[index % page_size]
}

pub struct PageWrite[T] {
pub:
	slot  int
	value T
}

pub fn (p &Pages[T]) update(mut writes []PageWrite[T]) !Pages[T] {
	if writes.len == 0 { return *p }
	if writes.len > 1 { writes.sort(a.slot < b.slot) }
	mut blocks := p.blocks.clone()
	mut previous := -1
	for write in writes {
		slot := write.slot
		if slot < 0 || slot >= p.len { return error('unknown slot') }
		if slot == previous { return error('duplicate slot') }
		block := slot / page_size
		if previous < 0 || previous / page_size != block {
			blocks[block] = Page[T]{p.blocks[block].values.clone()}
		}
		blocks[block].values[slot % page_size] = write.value
		previous = slot
	}
	return Pages[T]{blocks, p.len}
}
