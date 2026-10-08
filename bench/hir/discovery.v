module main

import modules.project {
	BuildConfig,
	Manifest,
	Search,
	WorkspaceSet,
}
import modules.testkit.io { Memory }
import modules.vfs { Store }

fn (b Benchmark) run_discovery() ! {
	sampling := Benchmark{int_max(1, b.iterations / 100)}
	for size in [10, 1000] {
		sampling.discovery(size)!
		sampling.capture_tree(size)!
	}
}

fn (b Benchmark) discovery(size int) ! {
	mut fs := Memory{}
	mut names := ['v.mod']
	for index in 0 .. size {
		name := 'm${index}'
		names << name
		fs.directories['/app/' + name] = ['item.v']
		next := (index + 1) % size
		fs.contents['/app/${name}/item.v'] = 'import m${next}'
	}
	manifest := "Module { name: 'app' base_url: '' dependencies: [] }"
	fs.directories['/app'] = names
	fs.contents['/app/v.mod'] = manifest
	config := BuildConfig.new(.linux, .amd64)
	entry := '/app/m0'
	mut metadata := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for metadata.next() {
		checksum += u64(Manifest.parse(manifest)!.name.len)
	}
	b.report('discovery/${size}/manifest', metadata.elapsed[1..])
	search := Search.read(fs, '/app', [])!
	initial := search.discover(fs, config, entry)!
	mut store := Store.new()
	initial_set := WorkspaceSet.new(initial)!
	membership := initial_set.install(mut store, project.empty_membership)!
	mut capture := Sampling{ iterations: b.iterations }
	for capture.next() {
		workspace := search.discover(fs, config, entry)!
		workspace_set := WorkspaceSet.new(workspace)!
		installed := workspace_set.install(mut store, membership)!
		checksum += u64(installed.modules.len)
	}
	b.report('discovery/${size}/refresh', capture.elapsed[1..])
	mut initialize := Sampling{ iterations: b.iterations }
	for initialize.next() {
		discovered := Search.read(fs, entry, [])!
		workspace := discovered.capture(fs, config, entry)!
		workspace_set := WorkspaceSet.new(workspace)!
		installed := workspace_set.install(mut store, membership)!
		assert installed.modules.len == size
		checksum += u64(installed.modules.len)
	}
	b.report('discovery/${size}/initialize', initialize.elapsed[1..])
	println('discovery/${size} checksum=${checksum}')
}

fn (b Benchmark) capture_tree(size int) ! {
	mut fs := Memory{}
	mut names := ['v.mod', 'main.v']
	fs.contents['/app/v.mod'] = 'Module {}'
	fs.contents['/app/main.v'] = 'fn main() {}'
	for index in 0 .. size {
		name := 'tool-${index}'
		names << name
		path := '/app/' + name
		fs.directories[path] = ['item.v']
		fs.contents[path + '/item.v'] = 'pub struct Item${index} {}'
	}
	fs.directories['/app'] = names
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', [])!
	mut store := Store.new()
	mut capture := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for capture.next() {
		workspace := search.capture(fs, config, '/app')!
		set := WorkspaceSet.new(workspace)!
		membership := set.install(mut store, project.empty_membership)!
		assert membership.modules.len == size + 1
		assert membership.owners.len == size + 1
		checksum += u64(membership.owners.len)
	}
	b.report('discovery/${size}/unimported', capture.elapsed[1..])
	println('discovery/${size}/unimported checksum=${checksum}')
}
