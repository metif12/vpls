module hir

import modules.syntax { Kind }
import modules.vfs { FileId }
import strings

@[noinit]
pub struct ItemId {
	serial u64
pub:
	file FileId
}

pub fn (a ItemId) < (b ItemId) bool {
	return if a.file == b.file {
		a.serial < b.serial
	} else {
		a.file < b.file
	}
}

@[heap; noinit]
pub struct Index {
	slots map[u64]int
pub:
	file    FileId
	surface Surface
	ids     []ItemId
}

pub fn (i &Index) item(id ItemId) ?Item {
	if id.file != i.file {
		return none
	}
	if slot := i.slots[id.serial] {
		return i.surface.items[slot]
	}
	return none
}

pub fn (i &Index) origin(id ItemId) ?Origin {
	if id.file != i.file {
		return none
	}
	if slot := i.slots[id.serial] {
		return i.surface.origins[slot]
	}
	return none
}

@[noinit]
pub struct Registry {
pub:
	file FileId
mut:
	next     u64 = 1
	previous &Index
}

pub fn Registry.new(file FileId) Registry {
	index := &Index{map[u64]int{}, file, Surface{}, []ItemId{}}
	return Registry{ file: file, previous: index }
}

pub fn (mut r Registry) clear() {
	r.previous = &Index{ file: r.file }
}

pub fn (mut r Registry) update(surface Surface) !&Index {
	previous := r.previous
	if previous.surface.same_semantics(surface) {
		mapped := Surface{ ...previous.surface, origins: surface.origins }
		index := &Index{ ...previous, surface: mapped }
		r.previous = index
		return index
	}
	mut next := r.next
	mut candidates := map[string]int{}
	mut links := []int{len: previous.ids.len}
	for slot := previous.surface.items.len - 1; slot >= 0; slot-- {
		item := previous.surface.items[slot]
		key := item.key(previous.ids)
		links[slot] = candidates[key]
		candidates[key] = slot + 1
	}
	mut ids := []ItemId{cap: surface.items.len}
	mut slots := map[u64]int{}
	slots.reserve(u32(surface.items.len))
	for slot, item in surface.items {
		id := r.match_id(item.key(ids), next, mut candidates, links)!
		next += u64(id.serial == next)
		ids << id
		slots[id.serial] = slot
	}
	index := &Index{slots, r.file, surface, ids}
	r.next = next
	r.previous = index
	return index
}

fn (r &Registry) match_id(key string, next u64,
	mut candidates map[string]int, links []int) !ItemId {
	candidate := candidates[key] - 1
	if candidate >= 0 {
		candidates[key] = links[candidate]
		return r.previous.ids[candidate]
	}
	if next == max_u64 {
		return error('declaration identity space exhausted')
	}
	return ItemId{next, r.file}
}

const identity_containers = [
	Kind.member_list,
	.global_list,
	.global_declaration,
	.comptime_block,
	.match_body,
]!

fn (item Item) key(ids []ItemId) string {
	parent := item.parent
	owner := if parent < 0 { u64(0) } else { ids[parent].serial }
	anchor := match true {
		item.kind in identity_containers { '' }
		item.names.len == 0 { item.signature }
		else { item.receiver }
	}
	mut key := Signature{strings.new_builder(64)}
	key.number(owner)
	key.bytes.write_u8(u8(item.kind))
	key.number(u64(item.names.len))
	for name in item.names {
		key.number(u64(name.len))
		key.bytes.write_string(name)
	}
	key.bytes.write_string(anchor)
	return key.bytes.str()
}

pub fn (i &Index) same_declarations(other &Index) bool {
	if voidptr(i) == voidptr(other) { return true }
	if i.file != other.file || i.ids != other.ids { return false }
	return i.surface.same_semantics(other.surface)
}
