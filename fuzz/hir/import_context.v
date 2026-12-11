module main

import modules.analysis { Project, Source }
import modules.project { BuildConfig, Module, Membership, Discovery }
import modules.testkit.io { Memory }
import modules.vfs { Store }
import rand

fn Campaign.import_contexts() ! {
	count := 2 + rand.intn(6)!
	mut files := {
		'/root/v.mod': 'Module {}'
	}
	mut entries := []string{cap: count}
	mut expected := map[string]string{}
	for index in 0 .. count {
		name := 'm${index}'
		path := '/root/' + name
		entries << path
		source := path + '/main.v'
		files[source] = 'import dep\nfn f(value dep.Item) {}'
		if rand.intn(3)! == 0 { continue }
		dependency := path + '/dep/item.v'
		files[dependency] = 'pub struct Item {}'
		expected['file://' + source] = 'file://' + dependency
	}
	config := BuildConfig.from_platform('linux', 'amd64')!
	discovery := Discovery{ fs: Memory.from_files(files), config: config }
	workspace := discovery.discover(directories: entries)!
	mut store := &Store{}
	membership := Membership.load(mut store, workspace)!
	mut inputs := []Module[analysis.Source]{cap: membership.modules.len}
	for item in membership.modules {
		sources := Campaign.sources(store, item.files)!
		inputs << Module[analysis.Source]{item.path, sources}
	}
	first := store.view(membership.modules[0].files[0])!
	snapshot := Project.new(first.revision, inputs, none)!
	for id, _ in membership.owners {
		source := snapshot.source(id) or { return error('missing source') }
		if !source.view.uri.ends_with('/main.v') { continue }
		link := snapshot.definition(id, 27)
		expected_uri := expected[source.view.uri] or { '' }
		assert (link != none) == (expected_uri != '')
		found := link or { continue }
		owner := found.target.symbol.owner.file
		target := snapshot.source(owner) or { return error('missing target') }
		assert target.view.uri == expected_uri
	}
}
