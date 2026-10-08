module main

import modules.project { BuildConfig, Directory, Workspace, WorkspaceSet }
import modules.testkit.io { Memory }
import modules.vfs { Store }

fn (b Benchmark) run_workspaces() ! {
	sampling := Benchmark{int_max(1, b.iterations / 100)}
	for size in [10, 1000] {
		sampling.workspace(size)!
	}
}

fn (b Benchmark) workspace(size int) ! {
	config := BuildConfig.new(.linux, .amd64)
	mut names := []string{cap: size * 3}
	mut fs := Memory{}
	for i in 0 .. size {
		name := 'item${i}_linux.v'
		names << name
		names << 'item${i}_windows.v'
		names << 'item${i}_default.v'
		fs.contents['/lib/' + name] = 'struct Item${i} {}'
	}
	fs.directories['/lib'] = names
	mut selection := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for selection.next() {
		checksum += u64(config.select(names).len)
	}
	b.report('workspace/${size}/selection', selection.elapsed[1..])
	directories := [Directory{'lib', '/lib'}]
	mut capture := Sampling{ iterations: b.iterations }
	mut store := Store.new()
	loaded := Workspace.read(fs, config, directories)!
	loaded_set := WorkspaceSet.new(loaded)!
	previous := loaded_set.install(mut store, project.empty_membership)!
	for capture.next() {
		current := Workspace.read(fs, config, directories)!
		current_set := WorkspaceSet.new(current)!
		membership := current_set.install(mut store, previous)!
		checksum += u64(membership.groups[0].modules[0].files.len)
	}
	b.report('workspace/${size}/refresh', capture.elapsed[1..])
	println('workspace/${size} checksum=${checksum}')
}
