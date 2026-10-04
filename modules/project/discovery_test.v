module project

import modules.testkit.filesystem { Memory }
import modules.vfs { Store }

fn discovery_files() Memory {
	listing := {
		'/app':             ['v.mod', 'main.v', 'local', 'dep']
		'/app/local':       ['a.v']
		'/app/dep':         ['local.v']
		'/stdlib':          ['dep', 'net']
		'/stdlib/dep':      ['unused.v']
		'/stdlib/net':      ['http']
		'/stdlib/net/http': ['http.v']
	}
	contents := {
		'/app/v.mod':              "Module { name: 'app' }"
		'/app/main.v':             'module main\nimport local\nimport missing'
		'/app/local/a.v':          'module local\nimport dep\nimport net.http'
		'/app/dep/local.v':        'import local\npub struct Item {}'
		'/stdlib/net/http/http.v': 'module http\nimport dep'
	}
	return Memory{ directories: listing, contents: contents }
}

fn test_discovery_follows_imports_cycles_precedence_and_missing_edges() {
	fs := discovery_files()
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	entry := Directory{'main', '/app'}
	workspace := Workspace.discover(fs, config, entry, search)!
	expected := ['main', 'local', 'dep', 'net.http']
	assert workspace.modules.map(it.path) == expected
	assert workspace.dependencies.len == 6
	assert workspace.dependencies[1].location is Missing
	mut store := Store.new()
	installed := workspace.install(mut store, none)!
	assert installed.modules.map(it.path) == expected
	assert installed.owners.len == 4
	assert store.id('file:///stdlib/dep/unused.v') == none
	before := store.view(installed.modules[0].files[0])!
	workspace.install(mut store, installed)!
	assert store.view(before.id)! == before
}

fn test_discovery_only_reads_selected_files_and_retains_conditional_edges() {
	mut fs := discovery_files()
	fs.directories['/app'] << 'excluded_windows.v'
	fs.contents['/app/main.v'] = '$if linux { import dep } ' +
		'$else { import local }\nimport net.\nfn f() { broken }'
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	entry := Directory{'main', '/app'}
	workspace := Workspace.discover(fs, config, entry, search)!
	assert workspace.modules.len == 4
	assert workspace.dependencies[0].path == 'dep'
	assert workspace.dependencies[1].path == 'local'
	assert workspace.dependencies.all(it.path != 'net')
	assert 'file:///app/excluded_windows.v' !in workspace.contents
}

fn test_discovery_rejects_conflicting_imports_aliases_and_read_errors() {
	mut fs := discovery_files()
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	entry := Directory{'main', '/app'}
	fs.directories['/app/local'] << 'dep'
	fs.directories['/app/local/dep'] = ['other.v']
	fs.contents['/app/local/dep/other.v'] = 'import local'
	if _ := Workspace.discover(fs, config, entry, search) {
		assert false
	}
	fs.directories['/app/local'] = ['a.v']
	fs.aliases['/app/dep'] = '/app/local'
	if _ := Workspace.discover(fs, config, entry, search) {
		assert false
	}
	fs.aliases.clear()
	fs.failures['/app/dep/local.v'] = true
	if _ := Workspace.discover(fs, config, entry, search) {
		assert false
	}
}

fn test_discovery_refresh_rechecks_missing_imports_and_removes_old_inputs() {
	mut fs := discovery_files()
	config := BuildConfig.new(.linux, .amd64)
	entry := Directory{'main', '/app'}
	search := Search.read(fs, '/app', ['/stdlib'])!
	first := Workspace.discover(fs, config, entry, search)!
	mut store := Store.new()
	membership := first.install(mut store, none)!
	fs.contents['/app/main.v'] = 'import missing'
	fs.directories['/app'] << 'missing'
	fs.directories['/app/missing'] = ['new.v']
	fs.contents['/app/missing/new.v'] = 'pub struct New {}'
	second := Workspace.discover(fs, config, entry, search)!
	installed := second.install(mut store, membership)!
	assert installed.modules.map(it.path) == ['main', 'missing']
	assert second.dependencies[0].location is Directory
	old := store.id('file:///app/local/a.v')?
	if _ := store.view(old) {
		assert false
	}
	assert first.dependencies[1].location is Missing
}

fn test_discovery_long_import_chain_uses_a_work_queue() {
	mut fs := Memory{}
	mut names := ['v.mod']
	fs.contents['/app/v.mod'] = 'Module {}'
	for index in 0 .. 1000 {
		name := 'm${index}'
		names << name
		fs.directories['/app/' + name] = ['item.v']
		fs.contents['/app/${name}/item.v'] = 'import m${index + 1}'
	}
	fs.directories['/app'] = names
	search := Search.read(fs, '/app', [])!
	entry := Directory{'m0', '/app/m0'}
	config := BuildConfig.new(.linux, .amd64)
	workspace := Workspace.discover(fs, config, entry, search)!
	assert workspace.modules.len == 1000
	assert workspace.dependencies.last().location is Missing
}

fn test_discovery_skips_file_shadows_and_directories_named_like_sources() {
	mut fs := discovery_files()
	fs.directories['/app'] << 'net'
	fs.contents['/app/net'] = 'executable'
	fs.directories['/app'] << 'nested.v'
	fs.directories['/app'] << 'item_linux.v'
	fs.directories['/app/item_linux.v'] = []string{}
	fs.directories['/app'] << 'item_default.v'
	fs.contents['/app/item_default.v'] = 'struct Fallback {}'
	fs.directories['/app/nested.v'] = ['hidden.v']
	fs.contents['/app/nested.v/hidden.v'] = 'import nonexistent'
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	entry := Directory{'main', '/app'}
	workspace := Workspace.discover(fs, config, entry, search)!
	assert workspace.modules.len == 4
	assert workspace.dependencies.all(it.path != 'nonexistent')
	assert workspace.contents.len == 5
	assert 'file:///app/item_default.v' in workspace.contents
}

fn test_discovery_rejects_missing_and_resolved_meanings_for_one_import() {
	mut fs := discovery_files()
	fs.contents['/app/main.v'] = 'import unknown\nimport local'
	fs.contents['/app/local/a.v'] = 'import unknown'
	fs.directories['/app/local'] << 'unknown'
	fs.directories['/app/local/unknown'] = ['item.v']
	fs.contents['/app/local/unknown/item.v'] = 'pub struct Item {}'
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', [])!
	entry := Directory{'main', '/app'}
	if _ := Workspace.discover(fs, config, entry, search) {
		assert false
	}
}

fn test_discovery_preserves_explicit_root_order_and_rejects_failed_lookup() {
	mut fs := discovery_files()
	fs.contents['/app/main.v'] = 'import remote'
	fs.directories['/first'] = ['remote']
	fs.directories['/first/remote'] = ['item.v']
	fs.contents['/first/remote/item.v'] = 'pub struct First {}'
	fs.directories['/second'] = ['remote']
	fs.directories['/second/remote'] = ['item.v']
	fs.contents['/second/remote/item.v'] = 'pub struct Second {}'
	mut roots := ['/first', '/second']
	search := Search.read(fs, '/app', roots)!
	roots[0] = '/second'
	config := BuildConfig.new(.linux, .amd64)
	entry := Directory{'main', '/app'}
	workspace := Workspace.discover(fs, config, entry, search)!
	assert 'file:///first/remote/item.v' in workspace.contents
	assert 'file:///second/remote/item.v' !in workspace.contents
	fs.failures['/first'] = true
	if _ := Workspace.discover(fs, config, entry, search) {
		assert false
	}
}
