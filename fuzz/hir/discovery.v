module main

import modules.project {
	BuildConfig,
	Manifest,
	Search,
	WorkspaceSet,
}
import modules.testkit.io { Memory }
import modules.vfs { Store }
import rand

fn Campaign.discovery() ! {
	size := 2 + rand.intn(14)!
	mut fs := Memory{}
	mut names := ['v.mod']
	mut edges := []int{len: size}
	for index in 0 .. size {
		name := 'm${index}'
		names << name
		directory := '/app/' + name
		fs.directories[directory] = ['item.v', 'excluded_windows.v']
		target := rand.intn(size + 1)!
		edges[index] = target
		fs.contents[directory + '/item.v'] = 'module ${name}\n' +
			'import m${target} as other\nimport m${target}\n'
	}
	manifest := "Module { name: 'app' dependencies: ['ignored'] }"
	fs.contents['/app/v.mod'] = manifest
	rand.shuffle(mut names)!
	fs.directories['/app'] = names
	search := Search.read(fs, '/app', [])!
	config := BuildConfig.new(.linux, .amd64)
	entry := '/app/m0'
	workspace := search.discover(fs, config, entry)!
	mut reachable := map[int]bool{}
	mut target := 0
	for target < size {
		if target in reachable { break }
		reachable[target] = true
		target = edges[target]
	}
	captured := search.capture(fs, config, '/app/m0')!
	mut auto_store := Store.new()
	captured_set := WorkspaceSet.new(captured)!
	automatic := captured_set.install(mut auto_store, project.empty_membership)!
	workspace_set := WorkspaceSet.new(workspace)!
	explicit := workspace_set.install(mut auto_store, automatic)!
	expected_paths := explicit.modules.map(it.path.identity())
	assert automatic.modules.map(it.path.identity()) == expected_paths
	mut store := Store.new()
	membership := workspace_set.install(mut store, project.empty_membership)!
	assert membership.modules.len == reachable.len
	assert membership.owners.len == reachable.len
	assert membership.modules.all(it.files.len == 1)
	for index, _ in reachable {
		assert membership.modules.any(it.path.identity() == '/app/m${index}')
	}
	id := membership.modules[0].files[0]
	before := store.view(id)!
	fresh := search.discover(fs, config, entry)!
	fresh_set := WorkspaceSet.new(fresh)!
	fresh_set.install(mut store, membership)!
	assert store.view(id)! == before
	fs.contents['/app/m0/item.v'] = 'import m0'
	updated := search.discover(fs, config, entry)!
	updated_set := WorkspaceSet.new(updated)!
	installed := updated_set.install(mut store, membership)!
	assert installed.modules.len == 1
	assert installed.modules[0].path.identity() == '/app/m0'
	mut cold := Store.new()
	cold_membership := updated_set.install(mut cold, project.empty_membership)!
	cold_id := cold_membership.modules[0].files[0]
	assert cold.view(cold_id)!.text.content == store.view(id)!.text.content
	assert before.text.content != store.view(id)!.text.content
	mutated := Campaign.mutate(manifest.bytes())!.bytestr()
	Manifest.parse(mutated) or { return }
}

fn Campaign.workspace_capture() ! {
	size := 2 + rand.intn(14)!
	mut fs := Memory{}
	mut expected := []string{cap: size}
	fs.contents['/app/v.mod'] = 'Module {}'
	for index in 0 .. size {
		parent := if index == 0 { '/app' } else { expected[rand.intn(index)!] }
		path := if index == 0 { parent } else { '${parent}/node-${index}' }
		if index > 0 { fs.directories[parent] << 'node-${index}' }
		fs.directories[path] = ['item.v', 'omitted_test.v', '.hidden']
		fs.contents[path + '/item.v'] = 'pub struct Item${index} {}'
		expected << path
	}
	fs.directories['/app'] << 'v.mod'
	fs.directories[expected.last()] << 'cycle'
	fs.aliases[expected.last() + '/cycle'] = '/app'
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', [])!
	workspace := search.capture(fs, config, '/app')!
	set := WorkspaceSet.new(workspace)!
	mut store := Store.new()
	membership := set.install(mut store, project.empty_membership)!
	mut actual := membership.modules.map(it.path.identity())
	expected.sort()
	actual.sort()
	assert actual == expected
	assert membership.owners.len == size
	assert workspace.dependencies().len == 0
}
