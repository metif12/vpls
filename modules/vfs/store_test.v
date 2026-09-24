module vfs

import modules.text { Edit, Position, Range }

fn test_overlay_masks_disk_until_close() {
	mut store := Store.new()
	id := store.set_disk('file:///main.v', 'disk')!
	assert store.open('file:///main.v', 4, 'editor')! == id
	opened := store.view(id)!
	store.set_disk('file:///main.v', 'external change')!
	assert store.view(id)!.text == opened.text
	store.close('file:///main.v')!
	closed := store.view(id)!
	assert closed.version == none
	assert closed.text.content == 'external change'
	assert opened.text.content == 'editor'
	assert opened.version? == 4
}

fn test_file_identity_survives_removal_and_reopening() {
	mut store := Store.new()
	id := store.open('untitled:test', -10, '')!
	store.close('untitled:test')!
	if _ := store.view(id) {
		assert false
	}
	assert store.open('untitled:test', -20, 'new')! == id
	store.set_disk('untitled:test', 'disk')!
	store.remove_disk('untitled:test')
	assert store.view(id)!.text.content == 'new'
}

fn test_versions_increase_without_requiring_consecutive_numbers() {
	mut store := Store.new()
	id := store.open('file:///x.v', -3, 'a')!
	store.change('file:///x.v', 20, [Edit{ text: 'b' }], .utf16)!
	view := store.view(id)!
	update := Edit{ text: 'c' }
	for version in [i32(-3), 19, 20] {
		if _ := store.change('file:///x.v', version, [update], .utf16) {
			assert false
		}
		assert store.view(id)! == view
	}
}

fn test_change_batch_is_atomic() {
	mut store := Store.new()
	id := store.open('file:///x.v', 1, 'abc')!
	before := store.view(id)!
	valid := Edit{ text: '😀' }
	invalid := Edit{Range{Position{0, 1}, Position{0, 2}}, 'x'}
	if _ := store.change('file:///x.v', 2, [valid, invalid], .utf16) {
		assert false
	}
	assert store.view(id)! == before
	store.change('file:///x.v', 2, [valid], .utf16)!
	assert store.view(id)!.text.content == '😀'
	assert before.text.content == 'abc'
}

fn test_duplicate_open_and_invalid_utf8_do_not_mutate_store() {
	mut store := Store.new()
	id := store.open('file:///x.v', 1, 'x')!
	before := store.view(id)!
	if _ := store.open('file:///x.v', 2, 'changed') {
		assert false
	}
	if _ := store.set_disk('file:///bad.v', [u8(0xff)].bytestr()) {
		assert false
	}
	assert store.id('file:///bad.v') == none
	assert store.view(id)! == before
}

fn test_closed_and_unknown_documents_reject_changes() {
	mut store := Store.new()
	if _ := store.change('untitled:x', 1, [], .utf8) {
		assert false
	}
	store.open('untitled:x', 1, '')!
	store.close('untitled:x')!
	if _ := store.change('untitled:x', 2, [], .utf8) {
		assert false
	}
	if _ := store.view(FileId(-1)) {
		assert false
	}
}

fn test_empty_uri_never_creates_a_file_identity() {
	mut store := Store.new()
	if _ := store.open('', 1, 'a') {
		assert false
	}
	if _ := store.set_disk('', 'a') {
		assert false
	}
	assert store.id('') == none
	assert store.open('untitled:x', 1, '')! == FileId(0)
}

fn test_identical_disk_content_preserves_revision_under_overlay() {
	mut store := Store.new()
	uri := 'file:///empty.v'
	id := store.set_disk(uri, '')!
	initial := store.view(id)!
	assert store.set_disk(uri, '')! == id
	assert store.view(id)! == initial
	store.open(uri, 1, 'editor')!
	opened := store.view(id)!
	assert store.set_disk(uri, '')! == id
	assert store.view(id)! == opened
	store.remove_disk(uri)
	removed := store.view(id)!
	assert store.set_disk(uri, '')! == id
	assert store.view(id)!.revision == removed.revision + 1
	store.close(uri)!
	assert store.view(id)!.text.content == ''
}
