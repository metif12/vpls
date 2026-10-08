module main

import modules.project {
	BuildConfig,
	Directory,
	Manifest,
	Search,
	Workspace,
	WorkspaceSet,
}
import modules.testkit.io { Memory }
import modules.vfs { Store }
import rand

fn Campaign.discovery() ! {
	size := 2 + rand.intn(14)!
	mut fs := Memory{}
	mut names := ['v.mod']
	mut edges := [][]int{len: size}
	for index in 0 .. size {
		name := 'm${index}'
		names << name
		directory := '/app/' + name
		fs.directories[directory] = ['item.v', 'excluded_windows.v']
		target := rand.intn(size + 1)!
		edges[index] = [target]
		fs.contents[directory + '/item.v'] = 'module ${name}\n' +
			'import m${target} as other\nimport m${target}\n'
	}
	manifest := "Module { name: 'app' dependencies: ['ignored'] }"
	fs.contents['/app/v.mod'] = manifest
	rand.shuffle(mut names)!
	fs.directories['/app'] = names
	search := Search.read(fs, '/app', [])!
	config := BuildConfig.new(.linux, .amd64)
	entry := Directory{'m0', '/app/m0'}
	workspace := Workspace.discover(fs, config, entry, search)!
	mut reachable := map[int]bool{}
	mut target := 0
	for target < size && target !in reachable {
		reachable[target] = true
		target = edges[target][0]
	}
	captured := search.capture(fs, config, '/app/m0')!
	mut auto_store := Store.new()
	captured_set := WorkspaceSet.new(captured)!
	automatic := captured_set.install(mut auto_store, project.empty_membership)!
	workspace_set := WorkspaceSet.new(workspace)!
	explicit := workspace_set.install(mut auto_store, automatic)!
	expected_paths := explicit.groups[0].modules.map(it.path)
	assert automatic.groups[0].modules.map(it.path) == expected_paths
	mut store := Store.new()
	membership := workspace_set.install(mut store, project.empty_membership)!
	assert membership.groups[0].modules.len == reachable.len
	assert membership.owners.len == reachable.len
	assert membership.groups[0].modules.all(it.files.len == 1)
	for index, _ in reachable {
		assert membership.groups[0].modules.any(it.path == 'm${index}')
	}
	id := membership.groups[0].modules[0].files[0]
	before := store.view(id)!
	fresh := Workspace.discover(fs, config, entry, search)!
	fresh_set := WorkspaceSet.new(fresh)!
	fresh_set.install(mut store, membership)!
	assert store.view(id)! == before
	fs.contents['/app/m0/item.v'] = 'import m0'
	updated := Workspace.discover(fs, config, entry, search)!
	updated_set := WorkspaceSet.new(updated)!
	installed := updated_set.install(mut store, membership)!
	assert installed.groups[0].modules.len == 1
	assert installed.groups[0].modules[0].path == 'm0'
	mut cold := Store.new()
	cold_membership := updated_set.install(mut cold, project.empty_membership)!
	cold_id := cold_membership.groups[0].modules[0].files[0]
	assert cold.view(cold_id)!.text.content == store.view(id)!.text.content
	assert before.text.content != store.view(id)!.text.content
	mutated := Campaign.mutate(manifest.bytes())!.bytestr()
	Manifest.parse(mutated) or { return }
}
