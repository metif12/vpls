module vfs

import modules.text { Edit, Position, Range, Snapshot }

fn test_open_alias_tracks_versions_and_is_removed_on_close() {
	mut store := &Store{}
	canonical := 'file:///canonical/item.v'
	alias := 'file:///linked/item.v'
	origin := UriAlias{canonical, alias}
	id := store.open(origin, 1, 'fn before() {}')!
	assert store.id(alias)? == id
	assert store.uri(id)! == canonical
	before := store.view(id)!
	store.change(alias, 2, [Edit{ text: 'fn after() {}' }], .utf16)!
	assert store.version(id)! == 2
	assert before.text.content == 'fn before() {}'
	assert store.view(id)!.text.content == 'fn after() {}'
	store.close(canonical)!
	assert store.id(alias) == none
	assert store.id(canonical)? == id
	next := UriAlias{'file:///other.v', alias}
	other := store.open(next, 1, '')!
	assert store.id(alias)? == other
	store.close(alias)!
	assert store.id(alias) == none
}

fn test_changes_visit_each_changed_file_once_and_stop_at_revision() {
	mut store := &Store{}
	a := store.set_disk('file:///a.v', 'first')!
	b := store.set_disk('file:///b.v', 'second')!
	c := store.set_disk('file:///c.v', 'third')!
	initial := store.view(a)!.revision
	store.update_disk(DiskChanges({
		'file:///b.v': ?string(none)
		'file:///a.v': ?string('changed')
	}))!
	mut batch := []FileId{}
	for id in store.changes(initial) { batch << id }
	assert batch == [a, b]
	for index in 0 .. 100 {
		store.set_disk('file:///a.v', 'version ${index}')!
	}
	mut changed := []FileId{}
	for id in store.changes(initial) { changed << id }
	assert changed == [a, b]
	mut all := []FileId{}
	for id in store.changes(0) { all << id }
	assert all == [a, b, c]
	assert store.files.len == 3
	latest := store.view(a)!.revision
	mut same := store.changes(latest)
	assert same.next() == none
}

fn test_changes_survive_failed_updates_and_reset_with_file_identity() {
	mut store := &Store{}
	a := store.open('untitled:change', 1, 'source')!
	revision := store.view(a)!.revision
	if _ := store.set_disk('file:///invalid', [u8(0xff)].bytestr()) {
		assert false
	}
	mut failed := store.changes(revision)
	assert failed.next() == none
	store.close('untitled:change')!
	store.reset()
	b := store.set_disk('file:///new.v', 'source')!
	assert !store.changes(revision).complete
	mut changed := []FileId{}
	for id in store.changes(revision) { changed << id }
	assert changed == [b]
	assert b > a
}

fn test_changed_files_include_batches_and_removed_inputs() {
	mut store := &Store{}
	a := store.set_disk('file:///a.v', 'first')!
	b := store.set_disk('file:///b.v', 'second')!
	initial := store.view(a)!.revision
	assert store.entry(a)?.changed <= initial
	assert store.entry(b)?.changed <= initial
	store.update_disk(DiskChanges({
		'file:///b.v': ?string(none)
		'file:///a.v': ?string('changed')
	}))!
	assert store.entry(a)?.changed > initial
	assert store.entry(b)?.changed > initial
	removed := store.view(a)!.revision
	store.open('file:///b.v', 1, 'overlay')!
	assert store.entry(a)?.changed == removed
	assert store.entry(b)?.changed > removed
	opened := store.view(b)!.revision
	store.change('file:///b.v', 2, [Edit{ text: 'edited' }], .utf16)!
	assert store.entry(b)?.changed > opened
	edited := store.view(b)!.revision
	store.close('file:///b.v')!
	assert store.entry(b)?.changed > edited
	assert store.entry(a)?.changed > initial
	assert store.entry(b)?.changed > initial
}

fn test_overlay_masks_disk_until_close() {
	mut store := &Store{}
	id := store.set_disk('file:///main.v', 'disk')!
	disk := store.disk(id)?
	assert store.open('file:///main.v', 4, 'editor')! == id
	opened := store.view(id)!
	assert store.disk(id)?.content == 'disk'
	store.set_disk('file:///main.v', 'external change')!
	assert store.disk(id)?.content == 'external change'
	assert disk.content == 'disk'
	assert store.view(id)!.text == opened.text
	assert store.visible_revision() == opened.revision
	store.remove_disk(opened.uri)
	assert store.current_at(id, opened.revision)
	store.set_disk(opened.uri, 'external change')!
	store.close('file:///main.v')!
	closed := store.view(id)!
	assert closed.version == none
	assert closed.text.content == 'external change'
	assert opened.text.content == 'editor'
	assert opened.version? == 4
}

fn test_close_discards_deferred_edits_without_changing_old_views() {
	mut store := &Store{}
	uri := 'file:///buffered.v'
	id := store.set_disk(uri, 'disk')!
	store.open(uri, 1, 'editor')!
	before := store.view(id)!
	range := Range{Position{}, Position{}}
	insert := Edit{range, '// 中😀\r\n'}
	for version in 2 .. 102 {
		store.change(uri, i32(version), [insert], .utf16)!
	}
	assert store.version(id)! == 101
	store.close(uri)!
	assert store.view(id)!.text.content == 'disk'
	assert before.text.content == 'editor'
	assert before.version? == 1
	assert store.open(uri, 1, 'reopened')! == id
	assert store.view(id)!.text.content == 'reopened'
	assert before.text.content == 'editor'
}

fn test_file_identity_survives_removal_and_reopening() {
	mut store := &Store{}
	id := store.open('untitled:test', -10, '')!
	assert store.disk(id) == none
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
	mut store := &Store{}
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
	mut store := &Store{}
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
	mut store := &Store{}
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
	mut store := &Store{}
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
	mut store := &Store{}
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
	mut store := &Store{}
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

fn test_idle_store_reclaims_identity_metadata_without_reusing_ids() {
	mut store := &Store{}
	original := store.open('untitled:first', 1, 'fn first() {}')!
	snapshot := store.view(original)!
	store.close(snapshot.uri)!
	store.reset()
	assert store.ids.len == 0
	assert store.files.len == 0
	for round in 0 .. 100 {
		uri := 'untitled:cycle-${round}'
		id := store.open(uri, 1, 'fn current() {}')!
		assert id > original
		assert store.view(id)!.uri == uri
		assert store.view(original) or { snapshot } == snapshot
		store.close(uri)!
		store.reset()
		assert store.ids.len == 0
		assert store.files.cap == 0
	}
	assert snapshot.text.content == 'fn first() {}'
}

fn test_change_order_matches_latest_revision_under_repeated_moves() {
	mut store := &Store{}
	mut ids := []FileId{}
	for slot in 0 .. 32 {
		ids << store.set_disk('file:///move${slot}.v', 'initial')!
	}
	mut seed := u64(37)
	for round in 0 .. 256 {
		seed = seed * 6364136223846793005 + 1
		id := ids[int((seed >> 32) % u64(ids.len))]
		view := store.view(id)!
		store.set_disk(view.uri, 'revision ${round}')!
		latest := store.view(id)!.revision
		since := latest - u64(round % 17)
		base := store.base
		mut expected := ids.filter(store.files[int(it) - base].changed > since)
		expected.sort_with_compare(fn [store, base] (a &FileId, b &FileId) int {
			left := store.files[int(*a) - base].changed
			right := store.files[int(*b) - base].changed
			return int(right) - int(left)
		})
		mut actual := []FileId{}
		for changed in store.changes(since) { actual << changed }
		assert actual == expected
	}
}

fn test_equal_disk_and_overlay_inputs_share_immutable_text() {
	mut store := &Store{}
	uri := 'file:///shared-input.v'
	id := store.set_disk(uri, 'fn first() {}')!
	disk := store.disk(id)?
	store.open(uri, 1, 'fn first() {}')!
	opened := store.view(id)!
	assert voidptr(opened.text) == voidptr(disk)
	assert opened.version? == 1
	edit := Edit{ text: 'fn second() {}' }
	store.change(uri, 2, [edit], .utf16)!
	changed := store.view(id)!
	assert store.disk(id)?.content == 'fn first() {}'
	store.set_disk(uri, 'fn second() {}')!
	assert voidptr(store.disk(id)?) == voidptr(changed.text)
	store.update_disk(DiskChanges({
		uri: ?string('fn third() {}')
	}))!
	assert store.view(id)!.text.content == 'fn second() {}'
	assert store.disk(id)?.content == 'fn third() {}'
	store.update_disk(DiskChanges({
		uri: ?string('fn second() {}')
	}))!
	assert voidptr(store.disk(id)?) == voidptr(changed.text)
	store.close(uri)!
	closed := store.view(id)!
	assert closed.version == none
	assert voidptr(closed.text) == voidptr(changed.text)
	assert disk.content == 'fn first() {}'
}

fn test_pending_overlay_survives_discovery_disk_updates_and_reopen() {
	mut store := &Store{}
	uri := 'file:///old.v'
	id := store.open(uri, 1, 'first\n')!
	end := Position{1, 0}
	append := Edit{Range{end, end}, 'second\n'}
	store.change(uri, 2, [append], .utf16)!
	captured := store.overlays()
	store.set_disk(uri, 'changed on disk')!
	document := store.entry(id)?.overlay?
	assert document.buffer !is &Snapshot
	store.close(uri)!
	store.open(uri, 1, 'new overlay')!
	mut old := captured[uri] or { panic('missing captured input') }
	assert old.snapshot().content == 'first\nsecond\n'
	assert store.view(id)!.text.content == 'new overlay'
}

fn test_tree_eviction_preserves_aliases_snapshots_and_batch_revisions() {
	mut store := &Store{}
	keep := store.set_disk('file:///other.v', 'keep')!
	folder := 'file:///lib'
	canonical := folder + '/open.v'
	alias := 'file:///redirect/open.v'
	origin := UriAlias{canonical, alias}
	opened := store.open(origin, 3, 'unsaved')!
	store.set_disk(alias, 'disk')!
	first := store.set_disk(folder + '/a.v', 'first')!
	second := store.set_disk(folder + '/nested/b.v', 'second')!
	redirect := ChangedUris.from(['file:///redirect', alias])
	store.retain_disk(redirect)
	assert store.disk(opened)?.content == 'disk'
	prior := store.view(first)!
	changed := ChangedUris.from([folder])
	store.retain_disk(changed)
	assert store.disk(opened) == none
	assert store.view(opened)!.text.content == 'unsaved'
	assert store.document_uri(opened)! == alias
	assert store.version(opened)! == 3
	after := store.view(keep)!.revision
	assert after == prior.revision + 1
	mut published := []FileId{}
	for id in store.changes(prior.revision) { published << id }
	assert published.sorted() == [first, second]
	assert prior.text.content == 'first'
	store.retain_disk(changed)
	assert store.view(keep)!.revision == after
	assert store.set_disk(alias, 'restored')! == opened
	store.close(alias)!
	closed := store.view(opened)!
	assert closed.text.content == 'restored'
	root := ChangedUris.from(['file:///'])
	store.retain_disk(root)
	released := store.changes(closed.revision)
	assert !released.complete
	assert released.revision == closed.revision + 1
	assert store.id(canonical) == none
	assert store.set_disk(canonical, 'new')! > second
}

fn test_alias_collision_cannot_partially_open_a_document() {
	mut store := &Store{}
	occupied := 'file:///existing.v'
	id := store.set_disk(occupied, 'existing')!
	before := store.view(id)!
	origin := UriAlias{'file:///new.v', occupied}
	if _ := store.open(origin, 1, 'new') {
		assert false
	}
	assert store.view(id)! == before
	assert store.open_count() == 0
	assert store.id(origin.canonical) == none
}

fn test_disk_index_retires_and_reloads_stable_ids() {
	mut store := &Store{}
	store.open('untitled:keep', 1, '')!
	folder := 'file:///pkg'
	uri := folder + '/nested/a.v'
	id := store.set_disk(uri, 'first')!
	store.remove_disk(uri)
	assert store.set_disk(uri, 'second')! == id
	key := folder + '/nested/'
	dir := store.directories.dirs[key] or { panic('missing directory') }
	assert dir.files == [int(id)]
	change := ChangedUris.from([folder])
	store.retain_disk(change)
	assert store.directories.dirs.len == 0
	after := store.visible_revision()
	store.retain_disk(change)
	assert store.visible_revision() == after
	assert store.set_disk(uri, 'third')! == id
	assert store.disk(id)?.content == 'third'
	store.retain_disk(change)
	assert store.disk(id) == none
}

fn test_disk_replacement_keeps_line_positions_and_noop_snapshot_identity() {
	mut store := &Store{}
	uri := 'file:///changed.v'
	id := store.set_disk(uri, 'a\r中\nx')!
	old := store.disk(id)?
	content := 'a\r\n😀\nx'
	store.set_disk(uri, content)!
	assert old.position(2, .utf16)! == Position{1, 0}
	disk := store.disk(id)?
	assert disk.position(7, .utf16)! == Position{1, 2}
	assert disk.position(8, .utf16)! == Position{2, 0}
	store.open(uri, 1, 'other')!
	store.change(uri, 2, [Edit{ text: content }], .utf16)!
	editor := store.view(id)!
	assert voidptr(editor.text) != voidptr(disk)
	store.set_disk(uri, content)!
	assert voidptr(store.disk(id)?) == voidptr(disk)
	assert store.view(id)!.revision == editor.revision
}
