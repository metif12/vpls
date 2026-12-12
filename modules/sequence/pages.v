module sequence

const page_size = 16

struct Page[T] {
mut:
	values [page_size]T
}

pub struct Pages[T] {
	blocks []&Page[T]
pub:
	len int
}

pub fn Pages.from[T](groups ...[]T) Pages[T] {
	mut size := 0
	for group in groups { size += group.len }
	count := (size + page_size - 1) / page_size
	mut blocks := []&Page[T]{len: count, init: &Page[T]{}}
	mut offset := 0
	for group in groups {
		for value in group {
			blocks[offset / page_size].values[offset % page_size] = value
			offset++
		}
	}
	return Pages[T]{blocks, size}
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
	mut boundary := 0
	for index, write in writes {
		slot := write.slot
		if slot < 0 || slot >= p.len { return error('unknown slot') }
		if index > 0 && slot == writes[index - 1].slot {
			return error('duplicate slot')
		}
		block := slot / page_size
		if slot >= boundary {
			blocks[block] = &Page[T]{ values: p.blocks[block].values }
			boundary = (block + 1) * page_size
		}
		blocks[block].values[slot % page_size] = write.value
	}
	return Pages[T]{blocks, p.len}
}
