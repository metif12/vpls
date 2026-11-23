module main

import modules.testkit.semantic
import modules.project {
	BuildConfig,
	Membership,
	Discovery,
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
	search := []string{}
	config := BuildConfig.from_platform('linux', 'amd64')!
	entry := '/app/m0'
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.discover(workspace_input, entry)!
	mut reachable := map[int]bool{}
	mut target := 0
	for target < size {
		if target in reachable { break }
		reachable[target] = true
		target = edges[target]
	}
	captured_modules := config.inventory(fs, '/app/m0')!
	captured_input := Discovery{ fs: fs, config: config, roots: search }
	captured := semantic.capture(captured_input, captured_modules)!
	mut auto_store := &Store{}
	automatic := Membership.load(mut auto_store, captured)!
	explicit := Membership.load(mut auto_store, workspace)!
	expected_paths := explicit.modules.map(it.path.identity())
	assert automatic.modules.map(it.path.identity()) == expected_paths
	mut store := &Store{}
	membership := Membership.load(mut store, workspace)!
	assert membership.modules.len == reachable.len
	assert membership.owners.len == reachable.len
	assert membership.modules.all(it.files.len == 1)
	for index, _ in reachable {
		assert membership.modules.any(it.path.identity() == '/app/m${index}')
	}
	id := membership.modules[0].files[0]
	before := store.view(id)!
	fresh_input := Discovery{ fs: fs, config: config, roots: search }
	fresh := semantic.discover(fresh_input, entry)!
	Membership.load(mut store, fresh)!
	assert store.view(id)! == before
	fs.contents['/app/m0/item.v'] = 'import m0'
	updated_input := Discovery{ fs: fs, config: config, roots: search }
	updated := semantic.discover(updated_input, entry)!
	installed := Membership.load(mut store, updated)!
	assert installed.modules.len == 1
	assert installed.modules[0].path.identity() == '/app/m0'
	mut cold := &Store{}
	cold_membership := Membership.load(mut cold, updated)!
	cold_id := cold_membership.modules[0].files[0]
	assert cold.view(cold_id)!.text.content == store.view(id)!.text.content
	assert before.text.content != store.view(id)!.text.content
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
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	inventory := config.inventory(fs, '/app')!
	workspace_input := Discovery{ fs: fs, config: config, roots: search }
	workspace := semantic.capture(workspace_input, inventory)!
	mut store := &Store{}
	membership := Membership.load(mut store, workspace)!
	mut actual := membership.modules.map(it.path.identity())
	expected.sort()
	actual.sort()
	assert actual == expected
	assert membership.owners.len == size
	for input in workspace.modules {
		assert (input.path as project.ResolvedModule).targets.len == 0
	}
}
