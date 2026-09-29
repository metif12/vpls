module vfs

fn test_disk_batch_changes_one_revision_and_preserves_snapshots() {
	mut store := Store.new()
	a := store.set_disk('file:///a', 'old a')!
	b := store.open('file:///b', 1, 'overlay')!
	c := store.set_disk('file:///c', 'removed')!
	before := store.view(a)!
	overlay := store.view(b)!
	contents := {
		'file:///a': 'new a'
		'file:///b': 'disk'
	}
	store.update_disk(contents, ['file:///c'])!
	assert store.view(a)!.revision == before.revision + 1
	assert store.view(b)!.revision == store.view(a)!.revision
	assert store.view(a)!.text.content == 'new a'
	assert before.text.content == 'old a'
	assert store.view(b)!.text == overlay.text
	assert store.id('file:///c')? == c
	if _ := store.view(c) {
		assert false
	}
	store.close('file:///b')!
	assert store.view(b)!.text.content == 'disk'
	unchanged := store.view(a)!
	store.update_disk(contents, ['file:///c'])!
	assert store.view(a)! == unchanged
}

fn test_invalid_disk_batch_has_no_partial_effects_or_new_identities() {
	mut store := Store.new()
	id := store.set_disk('file:///old', 'old')!
	removed := store.set_disk('file:///removed', 'retained')!
	before := store.view(id)!
	contents := {
		'file:///old': 'changed'
		'file:///new': 'new'
		'file:///bad': [u8(0xff)].bytestr()
	}
	if _ := store.update_disk(contents, []) {
		assert false
	}
	assert store.view(id)! == before
	assert store.id('file:///new') == none
	assert store.id('file:///bad') == none
	valid := {
		'file:///old': 'changed'
		'file:///new': 'new'
	}
	removals := ['', 'file:///old']
	for uri in removals {
		if _ := store.update_disk(valid, [uri]) {
			assert false
		}
		assert store.view(id)! == before
		assert store.id('file:///new') == none
	}
	if _ := store.update_disk(valid, ['absent', 'absent']) {
		assert false
	}
	duplicates := ['file:///removed', 'file:///removed']
	if _ := store.update_disk(valid, duplicates) {
		assert false
	}
	assert store.view(removed)!.text.content == 'retained'
	assert store.view(id)! == before
}
