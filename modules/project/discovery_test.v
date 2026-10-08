module project

import modules.testkit.io { Memory }
import modules.vfs { Store }

const discovered_module_paths = [
	'/app',
	'/app/local',
	'/app/dep',
	'/stdlib/net/http',
]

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
	entry := '/app'
	workspace := search.discover(fs, config, entry)!
	expected := discovered_module_paths
	assert workspace.modules.map(it.path.identity()) == expected
	edges := workspace.dependencies()
	assert edges.len == 6
	assert edges[1].location is Missing
	mut store := Store.new()
	workspace_set := WorkspaceSet.new(workspace)!
	installed := workspace_set.install(mut store, empty_membership)!
	assert installed.modules.map(it.path.identity()) == expected
	assert installed.owners.len == 4
	assert store.id('file:///stdlib/dep/unused.v') == none
	before := store.view(installed.modules[0].files[0])!
	workspace_set.install(mut store, installed)!
	assert store.view(before.id)! == before
}

fn test_discovery_only_reads_selected_files_and_retains_conditional_edges() {
	mut fs := discovery_files()
	fs.directories['/app'] << 'excluded_windows.v'
	fs.contents['/app/main.v'] = '$if linux { import dep } ' +
		'$else { import local }\nimport net.\nfn f() { broken }'
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	entry := '/app'
	workspace := search.discover(fs, config, entry)!
	assert workspace.modules.len == 4
	edges := workspace.dependencies()
	expected := ['dep', 'local', 'local', 'dep', 'net.http', 'dep']
	assert edges.map(it.path) == expected
	assert 'file:///app/excluded_windows.v' !in workspace.contents
}

fn test_discovery_keeps_contextual_imports_and_canonical_aliases() {
	mut fs := discovery_files()
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	entry := '/app'
	fs.directories['/app/local'] << 'dep'
	fs.directories['/app/local/dep'] = ['other.v']
	fs.contents['/app/local/dep/other.v'] = 'import local'
	local := search.discover(fs, config, entry)!
	local_edges := local.dependencies()
	local_target := Directory{'dep', '/app/local/dep'}
	global_target := Directory{'dep', '/app/dep'}
	local_edge := Dependency{'/app/local', 'dep', local_target}
	global_edge := Dependency{'/stdlib/net/http', 'dep', global_target}
	assert local_edge in local_edges
	assert global_edge in local_edges
	fs.directories['/app/local'] = ['a.v']
	fs.aliases['/app/dep'] = '/app/local'
	alias := search.discover(fs, config, entry)!
	assert alias.modules.len == 3
	alias_target := Directory{'dep', '/app/local'}
	alias_edge := Dependency{'/app/local', 'dep', alias_target}
	assert alias_edge in alias.dependencies()
	fs.aliases.clear()
	fs.failures['/app/dep/local.v'] = true
	if _ := search.discover(fs, config, entry) {
		assert false
	}
}

fn test_discovery_refresh_rechecks_missing_imports_and_removes_old_inputs() {
	mut fs := discovery_files()
	config := BuildConfig.new(.linux, .amd64)
	entry := '/app'
	search := Search.read(fs, '/app', ['/stdlib'])!
	first := search.discover(fs, config, entry)!
	mut store := Store.new()
	first_set := WorkspaceSet.new(first)!
	membership := first_set.install(mut store, empty_membership)!
	fs.contents['/app/main.v'] = 'import missing'
	fs.directories['/app'] << 'missing'
	fs.directories['/app/missing'] = ['new.v']
	fs.contents['/app/missing/new.v'] = 'pub struct New {}'
	second := search.discover(fs, config, entry)!
	second_set := WorkspaceSet.new(second)!
	installed := second_set.install(mut store, membership)!
	assert installed.modules.map(it.path.identity()) == ['/app', '/app/missing']
	assert second.dependencies()[0].location is Directory
	old := store.id('file:///app/local/a.v')?
	if _ := store.view(old) {
		assert false
	}
	assert first.dependencies()[1].location is Missing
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
	entry := '/app/m0'
	config := BuildConfig.new(.linux, .amd64)
	workspace := search.discover(fs, config, entry)!
	assert workspace.modules.len == 1000
	assert workspace.dependencies().last().location is Missing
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
	entry := '/app'
	workspace := search.discover(fs, config, entry)!
	assert workspace.modules.len == 4
	assert workspace.dependencies().all(it.path != 'nonexistent')
	assert workspace.contents.len == 5
	assert 'file:///app/item_default.v' in workspace.contents
}

fn test_discovery_preserves_missing_and_resolved_import_contexts() {
	mut fs := discovery_files()
	fs.contents['/app/main.v'] = 'import unknown\nimport local'
	fs.contents['/app/local/a.v'] = 'import unknown'
	fs.directories['/app/local'] << 'unknown'
	fs.directories['/app/local/unknown'] = ['item.v']
	fs.contents['/app/local/unknown/item.v'] = 'pub struct Item {}'
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', [])!
	entry := '/app'
	workspace := search.discover(fs, config, entry)!
	edges := workspace.dependencies()
	target := Directory{'unknown', '/app/local/unknown'}
	unresolved := Dependency{'/app', 'unknown', Missing.directory}
	resolved := Dependency{'/app/local', 'unknown', target}
	assert unresolved in edges
	assert resolved in edges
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
	entry := '/app'
	workspace := search.discover(fs, config, entry)!
	assert 'file:///first/remote/item.v' in workspace.contents
	assert 'file:///second/remote/item.v' !in workspace.contents
	fs.failures['/first'] = true
	if _ := search.discover(fs, config, entry) {
		assert false
	}
}

fn test_workspace_capture_connects_root_module_and_import_graph() {
	fs := discovery_files()
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	loaded := search.capture(fs, config, '/app')!
	assert loaded.modules.map(it.path.identity()) == discovered_module_paths
	assert loaded.contents.len == 4
	assert loaded.dependencies().len == 6
}

fn test_workspace_capture_container_directories_and_canonical_cycles() {
	listing := {
		'/root':         ['v.mod', 'library', 'loop', '.hidden']
		'/root/library': ['item.v']
	}
	contents := {
		'/root/v.mod':          'Module {}'
		'/root/library/item.v': 'module library\npub struct Item {}'
	}
	aliases := {
		'/root/loop': '/root'
	}
	fs := Memory{ directories: listing, contents: contents, aliases: aliases }
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/root', [])!
	loaded := search.capture(fs, config, '/root')!
	assert loaded.modules.map(it.path.identity()) == ['/root/library']
	assert loaded.contents.len == 1
}

fn test_workspace_capture_includes_nested_modules_below_source_directories() {
	listing := {
		'/app':              ['v.mod', 'main.v', 'child', 'tools-bin', '.cache']
		'/app/child':        ['item.v', 'nested', 'again']
		'/app/child/nested': ['item.v', 'hidden_windows.v', 'hidden_test.v']
		'/app/tools-bin':    ['item.v']
		'/app/.cache':       ['item.v']
	}
	contents := {
		'/app/v.mod':               'Module {}'
		'/app/main.v':              'module main\nfn main() {}'
		'/app/child/item.v':        'module child\npub struct Child {}'
		'/app/child/nested/item.v': 'module nested\npub struct Nested {}'
		'/app/tools-bin/item.v':    'module main\nfn tool() {}'
	}
	aliases := {
		'/app/child/again': '/app'
	}
	mut fs := Memory{
		directories: listing
		contents:    contents
		aliases:     aliases
	}
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', [])!
	loaded := search.capture(fs, config, '/app')!
	expected := ['/app', '/app/tools-bin', '/app/child', '/app/child/nested']
	assert loaded.modules.map(it.path.identity()) == expected
	assert loaded.contents.len == 4
	assert loaded.dependencies().len == 0
	fs.failures['/app/child/nested'] = true
	if _ := search.capture(fs, config, '/app') {
		assert false
	}
}

fn test_workspace_group_install_is_atomic_and_keeps_shared_dependencies() {
	mut fs := discovery_files()
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', ['/stdlib'])!
	first := search.capture(fs, config, '/app')!
	fs.contents['/stdlib/dep/unused.v'] = 'pub struct Dependency {}'
	fs.directories['/other'] = ['v.mod', 'item.v']
	fs.contents['/other/v.mod'] = 'Module {}'
	fs.contents['/other/item.v'] = 'import net.http\npub struct Other {}'
	other := Search.read(fs, '/other', ['/stdlib'])!
	second := other.capture(fs, config, '/other')!
	mut store := Store.new()
	first_second_set := WorkspaceSet.new(first, second)!
	memberships := first_second_set.install(mut store, empty_membership)!
	shared := store.id('file:///stdlib/net/http/http.v')?
	one := store.id('file:///app/main.v')?
	two := store.id('file:///other/item.v')?
	for id in [one, two] {
		scope := memberships.owners[id]
		modules := memberships.modules[scope.start..scope.end]
		assert modules.any(shared in it.files)
	}
	assert memberships.owners[shared] == memberships.owners[one]
	assert memberships.owners[one] != memberships.owners[two]
	before := store.view(shared)!
	assert before.revision == 1
	fs.contents['/other/item.v'] = u8(255).ascii_str()
	broken := other.capture(fs, config, '/other')!
	first_broken_set := WorkspaceSet.new(first, broken)!
	if _ := first_broken_set.install(mut store, memberships) {
		assert false
	}
	assert store.view(shared)! == before
	second_set := WorkspaceSet.new(second)!
	second_set.install(mut store, memberships)!
	assert store.view(shared)!.text == before.text
	removed := store.id('file:///app/main.v')?
	if _ := store.view(removed) {
		assert false
	}
}

fn test_discovery_resolves_siblings_and_the_package_directory_name() {
	listing := {
		'/app':            ['v.mod', 'nested', 'lib']
		'/app/nested':     ['one', 'two']
		'/app/nested/one': ['main.v']
		'/app/nested/two': ['item.v']
		'/app/lib':        ['item.v']
	}
	contents := {
		'/app/v.mod':             "Module { name: 'metadata' }"
		'/app/nested/one/main.v': 'import two\nimport app.lib'
		'/app/nested/two/item.v': 'pub struct Nearby {}'
		'/app/lib/item.v':        'pub struct Shared {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	search := Search.read(fs, '/app', [])!
	config := BuildConfig.new(.linux, .amd64)
	workspace := search.capture(fs, config, '/app/nested/one')!
	edges := workspace.dependencies()
	targets := [
		Directory{'app.lib', '/app/lib'},
		Directory{'two', '/app/nested/two'},
	]
	assert edges.map(it.location) == targets.map(Location(it))
	fs.directories['/app/nested/one'] << '.v.mod.stop'
	blocked := search.capture(fs, config, '/app/nested/one')!
	assert blocked.dependencies().all(it.location is Missing)
}
