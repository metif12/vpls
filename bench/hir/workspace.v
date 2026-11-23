module main

import modules.testkit.semantic
import modules.project { BuildConfig, Membership, Discovery, DirectoryListing }
import modules.testkit.io { Memory }
import modules.vfs { Store }

fn (b Benchmark) run_workspaces() ! {
	sampling := b.scaled(100)
	for size in [10, 1000] {
		sampling.workspace(size)!
	}
}

fn (b Benchmark) workspace(size int) ! {
	config := BuildConfig.from_platform('linux', 'amd64')!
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
	listing := DirectoryListing.read(fs, '/lib')!
	mut selection := Sampling{ batch: b }
	mut checksum := u64(0)
	for selection.next() {
		checksum += u64(listing.sources(config)!.len)
	}
	selection.report('workspace/${size}/sources')
	fs.directories['/'] = ['lib']
	search := []string{}
	mut capture := Sampling{ batch: b }
	mut store := &Store{}
	loaded_input := Discovery{ fs: fs, config: config, roots: search }
	loaded := semantic.discover(loaded_input, '/lib')!
	Membership.load(mut store, loaded)!
	for capture.next() {
		current_input := Discovery{ fs: fs, config: config, roots: search }
		current := semantic.discover(current_input, '/lib')!
		membership := Membership.load(mut store, current)!
		checksum += u64(membership.modules[0].files.len)
	}
	capture.report('workspace/${size}/refresh')
	println('workspace/${size} checksum=${checksum}')
}
