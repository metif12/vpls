module project

import modules.testkit.semantic
import modules.testkit.io { Memory }
import modules.vfs { Store }
import modules.parser { EntryPoint }
import modules.ast { ImportSummary }

struct CachedSource {
	uri     string
	content string
	imports &ImportSummary
}

fn (s CachedSource) cached_imports(uri string, content string) ?&ImportSummary {
	if uri != s.uri || content != s.content {
		return none
	}
	return s.imports
}

fn test_import_inputs_are_snapshots_and_missing_directories_are_rechecked() {
	mut fs := discovery_files()
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	uri := 'file:///app/main.v'
	text := 'import missing'
	fs.contents['/app/main.v'] = text
	parsed := EntryPoint.declarations.source(text)!
	summary := ImportSummary.read(parsed.tree.root())
	cache := CachedSource{uri, text, summary}
	mut store := &Store{}
	store.set_disk(uri, text)!
	inputs := SourceInputs{ cache: cache, store: store }
	discovery := Discovery{fs, config, search, inputs, []}
	missing := semantic.discover(discovery, '/app')!
	assert captured_file(missing, uri)?.syntax == none
	assert module_imports(missing, '/app') == {}
	fs.directories['/app'] << 'missing'
	fs.directories['/app/missing'] = ['item.v']
	fs.contents['/app/missing/item.v'] = 'pub struct Found {}'
	created_input := Discovery{fs, config, search, inputs, []}
	created := semantic.discover(created_input, '/app')!
	assert module_imports(created, '/app') == {
		'missing': '/app/missing'
	}
	fs.contents['/app/main.v'] = 'import local'
	retained_input := Discovery{fs, config, search, inputs, []}
	retained := semantic.discover(retained_input, '/app')!
	assert captured_file(retained, uri)?.disk? == text
	changed_input := Discovery{fs, config, search, SourceInputs{}, []}
	changed := semantic.discover(changed_input, '/app')!
	assert module_imports(changed, '/app') == {
		'local': '/app/local'
	}
	assert module_imports(missing, '/app') == {}
}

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
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	entry := '/app'
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.discover(workspace_input, entry)!
	expected := discovered_module_paths
	assert workspace.modules.map(it.path.identity()) == expected
	assert module_imports(workspace, '/app') == {
		'local': '/app/local'
	}
	assert module_imports(workspace, '/app/local') == {
		'dep':      '/app/dep'
		'net.http': '/stdlib/net/http'
	}
	mut store := &Store{}
	installed := Membership.load(mut store, workspace)!
	assert installed.modules.map(it.path.identity()) == expected
	assert installed.owners.len == 4
	assert store.id('file:///stdlib/dep/unused.v') == none
	before := store.view(installed.modules[0].files[0])!
	Membership.load(mut store, workspace)!
	assert store.view(before.id)! == before
}

fn test_discovery_only_reads_selected_files_and_retains_conditional_edges() {
	mut fs := discovery_files()
	fs.directories['/app'] << 'excluded_windows.v'
	fs.contents['/app/main.v'] = '$if linux { import dep } ' +
		'$else { import local }\nimport net.\nfn f() { broken }'
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	entry := '/app'
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.discover(workspace_input, entry)!
	assert workspace.modules.len == 4
	assert module_imports(workspace, '/app') == {
		'dep':   '/app/dep'
		'local': '/app/local'
	}
	assert module_imports(workspace, '/app/dep') == {
		'local': '/app/local'
	}
	assert captured_file(workspace, 'file:///app/excluded_windows.v') == none
}

fn test_discovery_keeps_contextual_imports_and_canonical_aliases() {
	mut fs := discovery_files()
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	entry := '/app'
	fs.directories['/app/local'] << 'dep'
	fs.directories['/app/local/dep'] = ['other.v']
	fs.contents['/app/local/dep/other.v'] = 'import local'
	local_input := Discovery{ fs: fs, config: config, roots: search }
	local := semantic.discover(local_input, entry)!
	assert module_imports(local, '/app/local')['dep'] == '/app/local/dep'
	assert module_imports(local, '/stdlib/net/http')['dep'] == '/app/dep'
	fs.directories['/app/local'] = ['a.v']
	fs.aliases['/app/dep'] = '/app/local'
	alias_input := Discovery{ fs: fs, config: config, roots: search }
	alias := semantic.discover(alias_input, entry)!
	assert alias.modules.len == 3
	assert module_imports(alias, '/app/local')['dep'] == '/app/local'
	fs.aliases.clear()
	fs.failures['/app/dep/local.v'] = true
	failed_input := Discovery{ fs: fs, config: config, roots: search }
	if _ := semantic.discover(failed_input, entry) {
		assert false
	}
}

fn test_discovery_refresh_rechecks_missing_imports_and_replaces_membership() {
	mut fs := discovery_files()
	config := BuildConfig.from_platform('linux', 'amd64')!
	entry := '/app'
	search := ['/stdlib']
	first_input := Discovery{ fs: fs, config: config, roots: search }
	first := semantic.discover(first_input, entry)!
	mut store := &Store{}
	membership := Membership.load(mut store, first)!
	fs.contents['/app/main.v'] = 'import missing'
	fs.directories['/app'] << 'missing'
	fs.directories['/app/missing'] = ['new.v']
	fs.contents['/app/missing/new.v'] = 'pub struct New {}'
	second_input := Discovery{ fs: fs, config: config, roots: search }
	second := semantic.discover(second_input, entry)!
	installed := Membership.load(mut store, second)!
	assert installed.modules.map(it.path.identity()) == ['/app', '/app/missing']
	assert module_imports(second, '/app') == {
		'missing': '/app/missing'
	}
	old := store.id('file:///app/local/a.v')?
	assert old !in installed.owners
	assert old in membership.owners
	assert module_imports(first, '/app') == {
		'local': '/app/local'
	}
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
	search := []string{}
	entry := '/app/m0'
	config := BuildConfig.from_platform('linux', 'amd64')!
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.discover(workspace_input, entry)!
	assert workspace.modules.len == 1000
	assert module_imports(workspace, '/app/m999') == {}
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
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	entry := '/app'
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.discover(workspace_input, entry)!
	assert workspace.modules.len == 4
	assert !workspace.modules.any(it.path.identity().ends_with('/nonexistent'))
	assert captured_count(workspace) == 5
	assert captured_file(workspace, 'file:///app/item_default.v') != none
}

fn test_discovery_preserves_missing_and_resolved_import_contexts() {
	mut fs := discovery_files()
	fs.contents['/app/main.v'] = 'import unknown\nimport local'
	fs.contents['/app/local/a.v'] = 'import unknown'
	fs.directories['/app/local'] << 'unknown'
	fs.directories['/app/local/unknown'] = ['item.v']
	fs.contents['/app/local/unknown/item.v'] = 'pub struct Item {}'
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	entry := '/app'
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.discover(workspace_input, entry)!
	assert module_imports(workspace, '/app') == {
		'local': '/app/local'
	}
	assert module_imports(workspace, '/app/local') == {
		'unknown': '/app/local/unknown'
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
	search := roots.clone()
	roots[0] = '/second'
	config := BuildConfig.from_platform('linux', 'amd64')!
	entry := '/app'
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.discover(workspace_input, entry)!
	assert captured_file(workspace, 'file:///first/remote/item.v') != none
	assert captured_file(workspace, 'file:///second/remote/item.v') == none
	fs.failures['/first'] = true
	failed_input := Discovery{ fs: fs, config: config, roots: search }
	if _ := semantic.discover(failed_input, entry) {
		assert false
	}
}

fn test_workspace_capture_connects_root_module_and_import_graph() {
	fs := discovery_files()
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	loaded_modules := config.inventory(fs, '/app')!
	loaded_input := Discovery{ fs: fs, config: config, roots: search }
	loaded := semantic.capture(loaded_input, loaded_modules)!
	assert loaded.modules.map(it.path.identity()) == discovered_module_paths
	assert captured_count(loaded) == 4
	local := module_imports(loaded, '/app/local')
	assert local['net.http'] == '/stdlib/net/http'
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
	aliases := { '/root/loop': '/root' }
	fs := Memory{ directories: listing, contents: contents, aliases: aliases }
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	loaded_modules := config.inventory(fs, '/root')!
	loaded_input := Discovery{ fs: fs, config: config, roots: search }
	loaded := semantic.capture(loaded_input, loaded_modules)!
	assert loaded.modules.map(it.path.identity()) == ['/root/library']
	assert captured_count(loaded) == 1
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
	aliases := { '/app/child/again': '/app' }
	mut fs := Memory{
		directories: listing
		contents:    contents
		aliases:     aliases
	}
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	loaded_modules := config.inventory(fs, '/app')!
	loaded_input := Discovery{ fs: fs, config: config, roots: search }
	loaded := semantic.capture(loaded_input, loaded_modules)!
	expected := ['/app', '/app/tools-bin', '/app/child', '/app/child/nested']
	assert loaded.modules.map(it.path.identity()) == expected
	assert captured_count(loaded) == 4
	for input in loaded.modules {
		assert (input.path as ResolvedModule).targets.len == 0
	}
	fs.failures['/app/child/nested'] = true
	accessible := loaded_modules.filter(!it.contains('/child/nested/'))
	assert config.inventory(fs, '/app')! == accessible
	if _ := config.inventory(fs, '/app/child/nested') {
		assert false
	}
}

fn test_workspace_group_install_is_atomic_and_keeps_shared_dependencies() {
	mut fs := discovery_files()
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	first_modules := config.inventory(fs, '/app')!
	first_input := Discovery{ fs: fs, config: config, roots: search }
	first := semantic.capture(first_input, first_modules)!
	fs.contents['/stdlib/dep/unused.v'] = 'pub struct Dependency {}'
	fs.directories['/other'] = ['v.mod', 'item.v']
	fs.contents['/other/v.mod'] = 'Module {}'
	fs.contents['/other/item.v'] = 'import net.http\npub struct Other {}'
	other := ['/stdlib']
	second_modules := config.inventory(fs, '/other')!
	second_input := Discovery{ fs: fs, config: config, roots: other }
	second := semantic.capture(second_input, second_modules)!
	mut store := &Store{}
	memberships := Membership.load(mut store, first, second)!
	shared := store.id('file:///stdlib/net/http/http.v')?
	one := store.id('file:///app/main.v')?
	two := store.id('file:///other/item.v')?
	for id in [one, two] {
		scope := memberships.owners[id]
		modules := memberships.modules[scope.start..scope.end]
		assert modules.any(shared in it.files)
	}
	shared_scope := memberships.owners[shared]
	first_scope := memberships.owners[one]
	assert shared_scope.start == first_scope.start
	assert shared_scope.end == first_scope.end
	assert !memberships.same_module(shared, one)
	assert memberships.owners[one] != memberships.owners[two]
	before := store.view(shared)!
	assert before.revision == 1
	fs.contents['/other/item.v'] = u8(255).ascii_str()
	broken_modules := config.inventory(fs, '/other')!
	broken_input := Discovery{ fs: fs, config: config, roots: other }
	broken := semantic.capture(broken_input, broken_modules)!
	if _ := Membership.load(mut store, first, broken) {
		assert false
	}
	assert store.view(shared)! == before
	Membership.load(mut store, second)!
	assert store.view(shared)!.text == before.text
	removed := store.id('file:///app/main.v')?
	assert removed in memberships.owners
	assert removed !in Membership.load(mut store, second)!.owners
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
	search := []string{}
	config := BuildConfig.from_platform('linux', 'amd64')!
	inventory := config.inventory(fs, '/app/nested/one')!
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.capture(workspace_input, inventory)!
	assert module_imports(workspace, '/app/nested/one') == {
		'app.lib': '/app/lib'
		'two':     '/app/nested/two'
	}
	fs.directories['/app/nested/one'] << '.v.mod.stop'
	blocked_modules := config.inventory(fs, '/app/nested/one')!
	blocked_input := Discovery{ fs: fs, config: config, roots: search }
	blocked := semantic.capture(blocked_input, blocked_modules)!
	assert module_imports(blocked, '/app/nested/one') == {}
}

fn test_discovery_uses_captured_text_and_preserves_overlay_precedence() {
	mut fs := discovery_files()
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	uri := 'file:///app/main.v'
	captured := 'module main
import local'
	overlay := 'module main
import missing'
	fs.failures['/app/main.v'] = true
	disk := { uri: captured }
	mut store := &Store{}
	store.open(uri, 1, overlay)!
	inputs := SourceInputs{ captured: disk, overlays: store.overlays() }
	workspace_input := Discovery{fs, config, search, inputs, []}
	workspace := semantic.discover(workspace_input, '/app')!
	assert captured_file(workspace, uri)?.disk? == captured
	assert module_imports(workspace, '/app') == {}
}

@[heap]
struct DirectoryReads {
mut:
	counts    map[string]int
	canonical map[string]int
	files     map[string]int
}

struct CountedDirectories {
	FileSystem
	reads &DirectoryReads
}

fn (f CountedDirectories) canonical(path string) !string {
	mut reads := f.reads
	reads.canonical[path]++
	return f.FileSystem.canonical(path)
}

fn (f CountedDirectories) entries(path string) ![]string {
	mut reads := f.reads
	reads.counts[path]++
	return f.FileSystem.entries(path)
}

fn (f CountedDirectories) read(path string) !string {
	mut reads := f.reads
	reads.files[path]++
	return f.FileSystem.read(path)
}

fn test_discovery_shares_sources_without_sharing_import_contexts() {
	listing := {
		'/one':           ['v.mod', 'main.v', 'dep']
		'/two':           ['v.mod', 'main.v', 'dep']
		'/one/dep':       ['item.v']
		'/two/dep':       ['item.v']
		'/stdlib':        ['shared']
		'/stdlib/shared': ['item.v']
	}
	contents := {
		'/one/v.mod':            'Module {}'
		'/two/v.mod':            'Module {}'
		'/one/main.v':           'import shared'
		'/two/main.v':           'import shared'
		'/one/dep/item.v':       'pub struct One {}'
		'/two/dep/item.v':       'pub struct Two {}'
		'/stdlib/shared/item.v': 'import dep'
	}
	memory := Memory{ directories: listing, contents: contents }
	fs := CountedDirectories{memory, &DirectoryReads{}}
	config := BuildConfig.from_platform('linux', 'amd64')!
	input := Discovery{ fs: fs, config: config, roots: ['/stdlib'] }
	uris := ['file:///one/main.v', 'file:///two/main.v']
	workspaces := input.discover(uris)!
	assert workspaces.len == 2
	uri := 'file:///stdlib/shared/item.v'
	first := captured_file(workspaces[0], uri)?.syntax?
	second := captured_file(workspaces[1], uri)?.syntax?
	assert voidptr(first) == voidptr(second)
	shared := contents['/stdlib/shared/item.v']
	expected := EntryPoint.declarations.source(shared)!
	assert first.tree.root().same_syntax(expected.tree.root())
	for workspace in workspaces {
		root := workspace.modules[0].path.identity()
		imports := module_imports(workspace, '/stdlib/shared')
		assert imports['dep'] == root + '/dep'
		mut isolated := &vfs.Store{}
		Workspace.install(mut isolated, workspace)!
		assert isolated.id('file://' + root + '/dep/item.v') != none
		other := if root == '/one' { '/two' } else { '/one' }
		assert isolated.id('file://' + other + '/dep/item.v') == none
	}
	assert fs.reads.files.len == contents.len
	for path, count in fs.reads.files {
		assert count == 1, path
	}
}

fn test_discovery_shares_directory_snapshots_between_search_and_imports() {
	fs := discovery_files()
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := ['/stdlib']
	observed := CountedDirectories{fs, &DirectoryReads{}}
	workspace_input := Discovery{ fs: observed, config: config, roots: search }
	workspace := semantic.discover(workspace_input, '/app')!
	assert workspace.modules.map(it.path.identity()) == discovered_module_paths
	assert observed.reads.counts.len > 0
	for path, count in observed.reads.counts {
		assert count == 1, path
	}
}

fn test_each_discovery_owns_a_fresh_directory_snapshot() {
	mut memory := discovery_files()
	observed := CountedDirectories{memory, &DirectoryReads{}}
	config := BuildConfig.from_platform('linux', 'amd64')!
	first := Discovery{ fs: observed, config: config, roots: ['/stdlib'] }
	workspace := semantic.discover(first, '/app')!
	assert workspace.modules.map(it.path.identity()) == discovered_module_paths
	for path, count in observed.reads.counts {
		assert count == 1, path
	}
	memory.directories['/app'] << 'new.v'
	memory.contents['/app/new.v'] = 'fn added() {}'
	second := Discovery{ fs: memory, config: config, roots: ['/stdlib'] }
	updated := semantic.discover(second, '/app')!
	assert captured_file(workspace, 'file:///app/new.v') == none
	assert captured_file(updated, 'file:///app/new.v')?.disk? == 'fn added() {}'
}

fn test_directory_sources_resolve_only_aliases_below_canonical_parents() {
	directories := {
		'/root':   ['first.v', 'linked.v', 'folder.v']
		'/folder': []string{}
	}
	contents := {
		'/root/first.v': 'fn first() {}'
		'/second.v':     'fn second() {}'
	}
	aliases := {
		'/alias':         '/root'
		'/root/linked.v': '/second.v'
		'/root/folder.v': '/folder'
	}
	memory := Memory{
		directories: directories
		contents:    contents
		aliases:     aliases
	}
	fs := CountedDirectories{memory, &DirectoryReads{}}
	listing := DirectoryListing.read(fs, '/alias')!
	config := BuildConfig.from_platform('linux', 'amd64')!
	expected := ['file:///root/first.v', 'file:///second.v']
	assert listing.sources(config)! == expected
	assert listing.path == '/root'
	assert fs.reads.canonical == {
		'/alias':         1
		'/root/linked.v': 1
	}
}

fn test_discovery_routes_overlays_to_their_own_directory_once() {
	directories := {
		'/app':     ['v.mod', 'main.v', 'dep']
		'/app/dep': ['item.v']
	}
	contents := {
		'/app/v.mod':      'Module {}'
		'/app/main.v':     'fn main() {}'
		'/app/dep/item.v': 'pub fn item() {}'
	}
	overlays := {
		'file:///app/main.v':        'import dep\nfn main() {}'
		'file:///app/scratch.v':     'import dep\nfn scratch() {}'
		'file:///unrelated/other.v': 'import missing'
		'untitled:scratch':          'import missing'
	}
	fs := Memory{ directories: directories, contents: contents }
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	mut store := &Store{}
	for uri, content in overlays { store.open(uri, 1, content)! }
	inputs := SourceInputs{ store: store, overlays: store.overlays() }
	loaded_input := Discovery{fs, config, search, inputs, []}
	loaded := semantic.discover(loaded_input, '/app')!
	expected := ['file:///app/main.v', 'file:///app/scratch.v']
	assert loaded.modules.len == 2
	assert loaded.modules[0].files.map(it.uri).sorted() == expected
	assert loaded.modules[1].files.map(it.uri) == ['file:///app/dep/item.v']
	main := captured_file(loaded, expected[0])?
	assert main.disk? == contents['/app/main.v']
	assert captured_file(loaded, 'file:///app/scratch.v')?.disk == none
}

fn module_imports(workspace Workspace, directory string) map[string]string {
	for input in workspace.modules {
		if input.path.identity() != directory { continue }
		resolved := input.path as ResolvedModule
		mut targets := map[string]string{}
		for target in resolved.targets {
			targets[target.module_path] = target.path
		}
		return targets
	}
	panic('missing module ${directory}')
}

fn captured_file(workspace Workspace, uri string) ?&CapturedFile {
	for input in workspace.modules {
		matches := input.files.filter(it.uri == uri)
		if matches.len > 0 { return matches[0] }
	}
	return none
}

fn captured_count(workspace Workspace) int {
	mut count := 0
	for input in workspace.modules { count += input.files.len }
	return count
}

fn test_alias_and_canonical_roots_share_one_module() {
	mut fs := discovery_files()
	fs.aliases['/alias'] = '/app'
	config := BuildConfig.from_platform('linux', 'amd64')!
	input := Discovery{ fs: fs, config: config, roots: ['/app'] }
	files := ['file:///alias/main.v', 'file:///app/main.v']
	loaded := input.discover(files)!
	assert loaded.len == 1
	roots := loaded[0].modules.map(it.path.identity())
	assert roots.count(it == '/app') == 1
}

fn test_manifest_subdirs_share_sources_across_entry_points() {
	directories := {
		'/app':                      ['v.mod', 'main.v', 'lib']
		'/app/lib':                  ['v.mod', 'src']
		'/app/lib/src':              ['v.mod', 'parts', 'base.v']
		'/app/lib/src/parts':        ['more', 'nested', 'link.v']
		'/app/lib/src/parts/more':   ['method.v']
		'/app/lib/src/parts/nested': ['v.mod', 'other.v']
	}
	manifest := "Module { subdirs: ['parts', 'parts/more'] }"
	contents := {
		'/app/v.mod':                        'Module {}'
		'/app/main.v':                       'import lib'
		'/app/lib/v.mod':                    "Module { base_url: 'src' }"
		'/app/lib/src/v.mod':                manifest
		'/app/lib/src/base.v':               'module lib'
		'/app/lib/src/parts/more/method.v':  'module lib'
		'/app/lib/src/parts/nested/v.mod':   'Module {}'
		'/app/lib/src/parts/nested/other.v': 'module nested'
	}
	aliases := {
		'/app/lib/src/parts/link.v': '/app/lib/src/base.v'
	}
	fs := Memory{
		directories: directories
		contents:    contents
		aliases:     aliases
	}
	config := BuildConfig.from_platform('linux', 'amd64')!
	root := 'file:///app/lib/src/'
	main := 'file:///app/main.v'
	method := root + 'parts/more/method.v'
	scratch := root + 'parts/more/scratch.v'
	mut store := &Store{}
	store.open(scratch, 1, 'module lib')!
	store.open(root + 'parts/nested/other.v', 1, 'module nested')!
	inputs := SourceInputs{ store: store, overlays: store.overlays() }
	discovery := Discovery{
		fs:     fs
		config: config
		roots:  ['/app']
		inputs: inputs
	}
	expected := [root + 'base.v', method, scratch]
	for entries in [[main], [method], [main, method], [method, main]] {
		both := Workspace.combine(discovery.discover(entries)!)!
		loaded := both.modules.filter(it.path.identity() == '/app/lib/src')
		assert loaded.len == 1
		assert loaded[0].files.map(it.uri) == expected
	}
}
