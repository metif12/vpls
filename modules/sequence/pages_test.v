module sequence

fn test_paged_updates_share_unmodified_storage_and_preserve_old_values() {
	values := []int{len: 200, init: index}
	original := Pages.from(values)
	mut writes := [PageWrite[int]{199, -199}, PageWrite[int]{1, -1}]
	writes << PageWrite[int]{2, -2}
	updated := original.update(mut writes)!
	assert voidptr(original.blocks[1]) == voidptr(updated.blocks[1])
	assert voidptr(original.blocks[0]) != voidptr(updated.blocks[0])
	assert original.at(1) == 1
	assert updated.at(1) == -1
	assert updated.at(2) == -2
	assert updated.at(199) == -199
}

fn test_duplicate_page_write_cannot_change_published_values() {
	original := Pages.from([10, 20, 30])
	mut writes := [PageWrite[int]{2, 40}, PageWrite[int]{2, 50}]
	if _ := original.update(mut writes) {
		assert false
	}
	assert original.at(2) == 30
}

fn test_published_pages_own_input_rows_across_edits() {
	mut rows := []int{len: page_size * 3, init: index}
	split := page_size + 1
	first := Pages.from(rows[..1], []int{}, rows[1..split], rows[split..])
	mut updates := [PageWrite[int]{page_size, -1}]
	second := first.update(mut updates)!
	rows[0] = -2
	updates[0] = PageWrite[int]{page_size, -3}
	assert first.at(0) == 0
	assert first.at(page_size) == page_size
	assert second.at(0) == 0
	assert second.at(page_size) == -1
}

struct PageValue {
	items []int
}

fn test_page_updates_share_immutable_values_and_replace_only_the_page() {
	items := []int{len: 128, init: index}
	values := [PageValue{items}, PageValue{items}]
	before := Pages.from(values)
	assert before.at(0).items.data == items.data
	replacement := [9, 8, 7]
	new_value := PageValue{replacement}
	mut writes := [PageWrite[PageValue]{0, new_value}]
	after := before.update(mut writes)!
	assert before.at(0).items == items
	assert after.at(0).items.data == replacement.data
	assert after.at(1).items.data == items.data
}

fn test_page_updates_cover_empty_partial_and_multiple_levels() {
	sizes := [0, 1, 16, 17, 256, 257, 4096, 4097]
	for size in sizes {
		values := []int{len: size, init: index}
		before := Pages.from(values)
		assert before.len == size
		mut writes := []PageWrite[int]{cap: size}
		for slot, value in values {
			writes << PageWrite[int]{slot, -value}
		}
		after := before.update(mut writes)!
		for id, value in values {
			assert after.at(id) == -value
		}
		assert after.len == size
	}
}

struct PageRevision {
	table  Pages[int]
	values []int
}

fn (r PageRevision) check() ? {
	assert r.table.len == r.values.len
	for id, value in r.values {
		assert r.table.at(id) == value
	}
}

fn test_page_updates_preserve_branched_snapshots_after_batched_replacements() {
	values := []int{len: 4200, init: index}
	mut revisions := [PageRevision{Pages.from(values), values}]
	mut state := u64(20261025)
	for round in 0 .. 40 {
		previous := revisions[round / 2]
		mut updated := previous.values.clone()
		mut changes := map[int]int{}
		for item in 0 .. 31 {
			state = state * 6364136223846793005 + 1
			id := int(state >> 32) % 4200
			value := round * 31 + item
			changes[id] = value
			updated[id] = value
		}
		mut writes := []PageWrite[int]{cap: changes.len}
		for slot, value in changes {
			writes << PageWrite[int]{slot, value}
		}
		table := previous.table.update(mut writes)!
		revisions << PageRevision{table, updated}
	}
	for revision in revisions { revision.check()? }
}

fn test_page_updates_discard_failed_updates_without_changing_the_input() {
	values := []int{len: 4200, init: index}
	before := Pages.from(values)
	slots := [0, 17, 258, 9000]
	mut writes := slots.map(PageWrite[int]{it, -1})
	if _ := before.update(mut writes) {
		assert false
	}
	for id, value in values {
		assert before.at(id) == value
	}
	writes.clear()
	empty := before.update(mut writes)!
	assert before.blocks.data == empty.blocks.data
}
