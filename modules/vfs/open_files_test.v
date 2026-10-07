module vfs

fn test_open_files_excludes_disk_only_and_closed_documents() {
	mut store := Store.new()
	store.set_disk('file:///disk.v', 'struct Disk {}')!
	assert store.open_files().len == 0
	first := store.open('untitled:first', 1, '')!
	second := store.open('untitled:second', 1, '')!
	assert store.open_files() == [first, second]
	store.close('untitled:first')!
	assert store.open_files() == [second]
	store.open('untitled:first', 3, '')!
	assert store.open_files() == [first, second]
}
