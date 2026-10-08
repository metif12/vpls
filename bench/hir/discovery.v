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

fn (b Benchmark) run_discovery() ! {
	sampling := Benchmark{int_max(1, b.iterations / 100)}
	for size in [10, 1000] {
		sampling.discovery(size)!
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
	entry := Directory{'m0', '/app/m0'}
	mut metadata := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for metadata.next() {
		checksum += u64(Manifest.parse(manifest)!.name.len)
	}
	b.report('discovery/${size}/manifest', metadata.elapsed[1..])
	search := Search.read(fs, '/app', [])!
	initial := Workspace.discover(fs, config, entry, search)!
	mut store := Store.new()
	initial_set := WorkspaceSet.new(initial)!
	membership := initial_set.install(mut store, project.empty_membership)!
	mut capture := Sampling{ iterations: b.iterations }
	for capture.next() {
		workspace := Workspace.discover(fs, config, entry, search)!
		workspace_set := WorkspaceSet.new(workspace)!
		installed := workspace_set.install(mut store, membership)!
		checksum += u64(installed.groups[0].modules.len)
	}
	b.report('discovery/${size}/refresh', capture.elapsed[1..])
	mut initialize := Sampling{ iterations: b.iterations }
	for initialize.next() {
		discovered := Search.read(fs, entry.path, [])!
		workspace := discovered.capture(fs, config, entry.path)!
		workspace_set := WorkspaceSet.new(workspace)!
		installed := workspace_set.install(mut store, membership)!
		assert installed.groups[0].modules.len == size
		checksum += u64(installed.groups[0].modules.len)
	}
	b.report('discovery/${size}/initialize', initialize.elapsed[1..])
	println('discovery/${size} checksum=${checksum}')
}
