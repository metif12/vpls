module vfs

fn test_disk_batch_changes_one_revision_and_preserves_snapshots() {
	mut store := &Store{}
	a := store.set_disk('file:///a', 'old a')!
	b := store.open('file:///b', 1, 'overlay')!
	c := store.set_disk('file:///c', 'removed')!
	before := store.view(a)!
	overlay := store.view(b)!
	contents := DiskChanges({
		'file:///a': ?string('new a')
		'file:///b': ?string('disk')
		'file:///c': ?string(none)
	})
	store.update_disk(contents)!
	assert store.view(a)!.revision == before.revision + 1
	assert store.view(b)!.revision == store.view(a)!.revision
	assert store.view(a)!.text.content == 'new a'
	assert before.text.content == 'old a'
	assert store.view(b)!.text == overlay.text
	assert !store.changed_since(b, overlay.revision)
	assert store.id('file:///c')? == c
	if _ := store.view(c) {
		assert false
	}
	store.close('file:///b')!
	assert store.view(b)!.text.content == 'disk'
	unchanged := store.view(a)!
	store.update_disk(contents)!
	assert store.view(a)! == unchanged
}

fn test_invalid_disk_batch_has_no_partial_effects_or_new_identities() {
	mut store := &Store{}
	id := store.set_disk('file:///old', 'old')!
	removed := store.set_disk('file:///removed', 'retained')!
	before := store.view(id)!
	contents := DiskChanges({
		'file:///old':     ?string('changed')
		'file:///new':     ?string('new')
		'file:///removed': ?string(none)
		'file:///bad':     ?string([u8(0xff)].bytestr())
	})
	if _ := store.update_disk(contents) {
		assert false
	}
	assert store.view(id)! == before
	assert store.id('file:///new') == none
	assert store.id('file:///bad') == none
	invalid := DiskChanges({
		'': ?string(none)
	})
	if _ := store.update_disk(invalid) {
		assert false
	}
	assert store.view(removed)!.text.content == 'retained'
	assert store.view(id)! == before
}
