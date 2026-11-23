module main

import modules.testkit.semantic
import modules.project {
	BuildConfig,
	Membership,
	Discovery,
}
import modules.testkit.io { Memory }
import modules.vfs { Store }

fn (b Benchmark) run_discovery() ! {
	sampling := b.scaled(100)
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
	config := BuildConfig.from_platform('linux', 'amd64')!
	entry := '/app/m0'
	mut checksum := u64(0)
	search := []string{}
	initial_input := Discovery{ fs: fs, config: config, roots: search }
	initial := semantic.discover(initial_input, entry)!
	mut store := &Store{}
	Membership.load(mut store, initial)!
	mut capture := Sampling{ batch: b }
	for capture.next() {
		discovery := Discovery{ fs: fs, config: config, roots: search }
		workspace := semantic.discover(discovery, entry)!
		installed := Membership.load(mut store, workspace)!
		checksum += u64(installed.modules.len)
	}
	capture.report('discovery/${size}/refresh')
	mut initialize := Sampling{ batch: b }
	for initialize.next() {
		discovered := []string{}
		inventory := config.inventory(fs, entry)!
		discovery := Discovery{ fs: fs, config: config, roots: discovered }
		workspace := semantic.capture(discovery, inventory)!
		installed := Membership.load(mut store, workspace)!
		if installed.modules.len != size {
			panic('discovery: benchmark expectation failed')
		}
		checksum += u64(installed.modules.len)
	}
	initialize.report('discovery/${size}/initialize')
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
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	mut store := &Store{}
	mut capture := Sampling{ batch: b }
	mut checksum := u64(0)
	for capture.next() {
		inventory := config.inventory(fs, '/app')!
		discovery := Discovery{ fs: fs, config: config, roots: search }
		workspace := semantic.capture(discovery, inventory)!
		membership := Membership.load(mut store, workspace)!
		if membership.modules.len != size + 1 {
			panic('discovery: benchmark expectation failed')
		}
		if membership.owners.len != size + 1 {
			panic('discovery: benchmark expectation failed')
		}
		checksum += u64(membership.owners.len)
	}
	capture.report('discovery/${size}/unimported')
	println('discovery/${size}/unimported checksum=${checksum}')
}
