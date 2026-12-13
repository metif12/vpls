module vfs

struct CatalogFile {
	uri string
}

fn test_source_files_evict_exact_and_descendant_uris_once() {
	mut files := SourceFiles[CatalogFile]{}
	folder := 'file:///a'
	sibling := 'file:///a-b/keep.v'
	virtual := 'untitled:open'
	children := [folder + '/deep/one.v', folder + '/two.v']
	touched := [folder, children[0], children[1], 'file:///item.v']
	for uri in touched { files[uri] = CatalogFile{uri} }
	for uri in [sibling, virtual] { files[uri] = CatalogFile{uri} }
	uris := [folder, folder + '/deep', 'file:///item.v', folder]
	change := ChangedUris.from(uris)
	removed := files.prune(change).map(it.uri).sorted()
	assert removed == touched.sorted()
	assert files.len == 2
	assert sibling in files
	assert virtual in files
	assert files.prune(change).len == 0
	files[children[0]] = CatalogFile{children[0]}
	assert files.prune(change).map(it.uri) == [children[0]]
	root := ChangedUris.from(['file:///'])
	assert files.prune(root).map(it.uri) == [sibling]
	assert files.len == 1
	assert virtual in files
}

fn test_point_eviction_preserves_its_peers() {
	mut files := SourceFiles[CatalogFile]{}
	base := 'file:///pkg/'
	uris := ['first.v', 'second.v', 'last.v'].map(base + it)
	for uri in uris { files[uri] = CatalogFile{uri} }
	assert files.take(uris[0])?.uri == uris[0]
	assert files[uris[2]]!.uri == uris[2]
	files[uris[2]] = CatalogFile{uris[2]}
	assert files.len == 2
	assert files.take(uris[2])?.uri == uris[2]
	assert files.take(uris[2]) == none
	assert files.take(uris[1])?.uri == uris[1]
	assert files.len == 0
}

fn test_changed_uris_match_components_in_overlapping_batches() {
	child_first := ['/app/lib', '/other', '/app']
	parent_first := ['/app', '/other', '/app/lib']
	affected := [
		'file:///app',
		'file:///app/lib/item.v',
		'file:///other/item.v',
	]
	remaining := [
		'file:///',
		'file:///apple/item.v',
		'file:///otherwise/item.v',
		'file:///third/item.v',
	]
	virtual := 'untitled:unsaved'
	for order in [child_first, parent_first] {
		changed := ChangedUris.from(order.map('file://' + it))
		mut files := SourceFiles[CatalogFile]{}
		for uri in affected { files[uri] = CatalogFile{uri} }
		for uri in remaining { files[uri] = CatalogFile{uri} }
		files[virtual] = CatalogFile{virtual}
		assert files.prune(changed).map(it.uri).sorted() == affected
		root := ChangedUris.from(['file:///'])
		assert files.prune(root).map(it.uri).sorted() == remaining
		assert files[virtual]!.uri == virtual
	}
}

fn test_overlaps_and_punctuation_select_disjoint_directory_roots() {
	parent := 'file:///pkg'
	sibling := parent + '-v'
	deep := parent + '/deep'
	mut roots := [deep, sibling, parent + '/', deep, parent]
	for _ in 0 .. 2 {
		changes := ChangedUris.from(roots)
		assert changes.prefixes == [sibling + '/', parent + '/']
		roots.reverse_in_place()
	}
	mut files := SourceFiles[CatalogFile]{}
	child := deep + '/a.v'
	members := [parent, parent + '/', child]
	for uri in members { files[uri] = CatalogFile{uri} }
	only_dir := ChangedUris.from([parent + '/'])
	assert files.prune(only_dir).map(it.uri).sorted() == [parent + '/', child]
	assert files[parent]!.uri == parent
}
