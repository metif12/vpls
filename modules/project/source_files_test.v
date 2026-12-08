module project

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
	for uri in touched { files.put(CatalogFile{uri}) }
	for uri in [sibling, virtual] { files.put(CatalogFile{uri}) }
	mut change := EntryScope{}
	for path in ['/a', '/a/deep', '/item.v', '/a'] {
		change.exclude(LocalPath(path))!
	}
	removed := files.prune(change).map(it.uri).sorted()
	assert removed == touched.sorted()
	assert files.len() == 2
	assert files.get(sibling) != none
	assert files.get(virtual) != none
	assert files.prune(change).len == 0
	files.put(CatalogFile{children[0]})
	assert files.prune(change).map(it.uri) == [children[0]]
	change.exclude(LocalPath('/'))!
	assert files.prune(change).map(it.uri) == [sibling]
	assert files.len() == 1
	assert files.get(virtual) != none
}

fn test_point_eviction_preserves_the_moved_file_and_directory_membership() {
	mut files := SourceFiles[CatalogFile]{}
	base := 'file:///pkg/'
	uris := ['first.v', 'second.v', 'last.v'].map(base + it)
	for uri in uris { files.put(CatalogFile{uri}) }
	assert files.take(uris[0])?.uri == uris[0]
	assert files.get(uris[2])?.uri == uris[2]
	files.put(CatalogFile{uris[2]})
	assert files.len() == 2
	assert files.take(uris[2])?.uri == uris[2]
	assert files.take(uris[2]) == none
	assert files.take(uris[1])?.uri == uris[1]
	assert files.len() == 0
}
