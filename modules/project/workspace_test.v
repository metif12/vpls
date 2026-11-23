module project

import modules.testkit.semantic
import modules.sequence { deduplicate }
import os
import modules.testkit.io { Memory }
import modules.vfs { Store }

fn test_workspace_capture_selection_install_and_refresh() {
	listing := {
		'/':    ['app', 'lib']
		'/app': ['main.v']
		'/lib': ['item_windows.v', 'item_linux.v', 'extra.v']
	}
	contents := {
		'/app/main.v':         'import lib\nfn f() lib.Item {}'
		'/lib/item_linux.v':   'pub struct Item {}'
		'/lib/item_windows.v': 'pub struct Other {}'
		'/lib/extra.v':        'pub struct Extra {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	search := ['/']
	config := BuildConfig.from_platform('linux', 'amd64')!
	loaded_input := Discovery{ fs: fs, config: config, roots: search }
	loaded := semantic.discover(loaded_input, '/app', '/lib')!
	mut store := &Store{}
	membership := Membership.load(mut store, loaded)!
	modules := membership.modules
	assert modules.map(it.path.identity()) == ['/app', '/lib']
	assert modules[1].files.len == 2
	assert store.id('file:///lib/item_windows.v') == none
	app := store.id('file:///app/main.v')?
	lib := store.id('file:///lib/item_linux.v')?
	before := store.view(app)!
	assert before.revision == 1
	assert store.view(lib)!.revision == 1
	Membership.load(mut store, loaded)!
	assert store.view(app)! == before
	fs.contents['/lib/item_linux.v'] = 'pub struct Updated {}'
	fs.directories['/lib'] = ['item_linux.v']
	updated_input := Discovery{ fs: fs, config: config, roots: search }
	updated := semantic.discover(updated_input, '/app', '/lib')!
	Membership.load(mut store, updated)!
	assert store.view(app)!.text == before.text
	assert store.view(app)!.revision == 2
	assert store.view(lib)!.text.content == 'pub struct Updated {}'
	file := loaded.modules[1].files.filter(it.uri.ends_with('/item_linux.v'))
	assert file[0].disk? == 'pub struct Item {}'
	extra := store.id('file:///lib/extra.v')?
	current := Membership.load(mut store, updated)!
	assert extra !in current.owners
	assert store.view(extra)!.text.content == 'pub struct Extra {}'
}

fn test_discovery_rejects_unreadable_and_invalid_directory_entries() {
	mut fs := Memory{
		directories: {
			'/lib': ['item.v']
		}
		contents:    {
			'/lib/item.v': 'struct Item {}'
		}
	}
	fs.directories['/'] = ['lib']
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	fs.failures['/lib/item.v'] = true
	failed_input := Discovery{ fs: fs, config: config, roots: search }
	if _ := semantic.discover(failed_input, '/lib') {
		assert false
	}
	fs.failures.clear()
	fs.directories['/lib'] = ['../item.v']
	invalid_input := Discovery{ fs: fs, config: config, roots: search }
	if _ := semantic.discover(invalid_input, '/lib') {
		assert false
	}
}

fn test_workspace_uris_escape_paths_and_invalid_text_is_atomic() {
	listing := { '/src #中': ['a %.v', 'b.v'] }
	contents := {
		'/src #中/a %.v': 'struct Item {}'
		'/src #中/b.v':   'struct Valid {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	fs.directories['/'] = fs.directories.keys().map(it.all_after_last('/'))
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	loaded_input := Discovery{ fs: fs, config: config, roots: search }
	loaded := semantic.discover(loaded_input, '/src #中')!
	mut store := &Store{}
	membership := Membership.load(mut store, loaded)!
	uri := 'file:///src%20%23%E4%B8%AD/a%20%25.v'
	id := store.id(uri)?
	before := store.view(id)!
	fs.contents['/src #中/a %.v'] = 'struct Changed {}'
	fs.contents['/src #中/b.v'] = [u8(0xff)].bytestr()
	invalid_input := Discovery{ fs: fs, config: config, roots: search }
	invalid := semantic.discover(invalid_input, '/src #中')!
	if _ := Membership.load(mut store, invalid) {
		assert false
	}
	assert store.view(id)! == before
}

fn test_workspace_uri_conversion_preserves_escaped_paths() {
	cases := {
		'file:///a//b/../c':              '/a/c'
		'file:///a/.hidden/d.e-f_~':      '/a/.hidden/d.e-f_~'
		'file:///tmp/a%20b':              '/tmp/a b'
		'file://localhost/tmp/%E4%B8%AD': '/tmp/中'
		'file:///tmp/a%23b%25':           '/tmp/a#b%'
	}
	for uri, path in cases {
		assert LocalPath.from_uri(uri)! == path
	}
}

fn test_workspace_uri_rejects_remote_relative_and_invalid_paths() {
	cases := [
		'untitled:workspace',
		'https://host/project',
		'file://remote/project',
		'file:relative',
		'file:///tmp/%00',
		'file:///tmp/%zz',
		'file:///tmp?query=1',
		'file:///tmp#fragment',
	]
	for uri in cases {
		LocalPath.from_uri(uri) or { continue }
		assert false, uri
	}
}

fn test_source_roots_preserve_identity_after_deletion_through_aliases() {
	root := os.join_path(os.temp_dir(), 'vpls-roots-${os.getpid()}')
	os.mkdir_all(root + '/actual dir')!
	defer { os.rmdir_all(root) or { panic(err) } }
	os.symlink(root + '/actual dir', root + '/alias')!
	alias := Directory.uri(root + '/alias')!
	scope := SourceRoot.new(alias)!
	uri := alias + '/missing%20file.v'
	canonical := LocalPath.from_uri(uri)!.canonical_uri()!
	assert scope.contains(canonical)
	assert canonical == Directory.uri(root + '/actual dir/missing file.v')!
	os.write_file(root + '/actual dir/missing file.v', 'struct Item {}')!
	assert LocalPath.from_uri(uri)!.canonical_uri()! == canonical
	os.rm(root + '/actual dir/missing file.v')!
	assert LocalPath.from_uri(uri)!.canonical_uri()! == canonical
	hidden := LocalPath.from_uri(alias + '/%2ehidden/file.v')!.canonical_uri()!
	assert !scope.contains(hidden)
	assert !scope.contains(Directory.uri(root + '/actual dir-sibling/file.v')!)
}

fn test_directory_identity_distinguishes_files_links_and_directory_cycles() {
	root := os.join_path(os.temp_dir(), 'vpls-entry-${os.getpid()}')
	os.mkdir_all(root + '/src')!
	os.mkdir_all(root + '/other')!
	defer { os.rmdir_all(root) or { panic(err) } }
	os.write_file(root + '/src/first.v', 'fn first() {}')!
	os.write_file(root + '/other/second.v', 'fn second() {}')!
	os.symlink(root + '/src', root + '/alias')!
	os.symlink(root + '/other/second.v', root + '/src/linked.v')!
	os.symlink('first.v', root + '/src/a.v')!
	os.symlink('linked.v', root + '/src/b.v')!
	os.symlink(root + '/other', root + '/src/folder.v')!
	os.symlink(root + '/src', root + '/src/again')!
	fs := Disk{}
	config := BuildConfig.from_platform('linux', 'amd64')!
	listing := DirectoryListing.read(fs, root + '/alias')!
	first := Directory.uri(root + '/src/first.v')!
	second := Directory.uri(root + '/other/second.v')!
	assert listing.sources(config)! == [first, second]
	file_link := EntryKind.file | .link
	directory_link := EntryKind.directory | .link
	assert fs.kind(root + '/src/linked.v')! == file_link
	assert fs.kind(root + '/src/folder.v')! == directory_link
	mut inventory := config.inventory(fs, root + '/alias')!
	inventory.sort()
	deduplicate(mut inventory)
	assert inventory == [first, second].sorted()
	os.symlink(root + '/missing.v', root + '/src/broken.v')!
	changed := DirectoryListing.read(fs, root + '/alias')!
	assert changed.sources(config)! == [first, second]
}
