module main

import modules.vfs
import modules.lsp
import modules.project { BuildConfig, Discovery }
import modules.rpc { Payload }
import modules.testkit.io { Memory }
import modules.testkit.protocol { Client }
import rand

fn Campaign.workspaces() ! {
	targets := ['linux', 'windows']
	target := targets[rand.intn(targets.len)!]
	config := BuildConfig.from_platform(target, 'amd64')!
	names := [
		'item_default.v',
		'item_linux.v',
		'item_windows.v',
		'feature_d_feature.v',
		'feature_notd_feature.v',
		'item_test.v',
		'item.js.v',
		'item.arm64.v',
	]
	mut shuffled := names.clone()
	rand.shuffle(mut shuffled)!
	active := 'item_${target}.v'
	feature_file := 'feature_notd_feature.v'
	expected := [feature_file, active]
	assert Memory.selected(config, shuffled)! == expected
	assert Memory.selected(config, expected)! == expected
	mutated := Campaign.mutate(active)!
	if !mutated.contains_any('/\\') && !mutated.contains_u8(0) {
		selected := Memory.selected(config, [mutated])!
		assert Memory.selected(config, selected)! == selected
	}
	prefix := '/* x */ '.repeat(rand.intn(8)!)
	content := prefix + 'pub struct Item {}'
	listing := {
		'/':    ['app', 'lib']
		'/app': ['main.v']
		'/lib': shuffled
	}
	contents := {
		'/app/main.v':          'import lib as api\nfn f() api.Item {}'
		'/lib/' + active:       content
		'/lib/' + feature_file: 'pub struct Feature {}'
		'/lib/item_default.v':  'pub struct Item {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	search := ['/']
	loader := Discovery{ fs: &fs, config: config, roots: search }
	provider := protocol.Workspace{ store: &vfs.Store{}, loader: loader }
	mut client := Client.initialize('{}', source: provider)!
	params := '{"textDocument":{"uri":"file:///app/main.v"},' +
		'"position":{"line":1,"character":11}}'
	response := client.request('textDocument/definition', params)!
	payload := response.outcome as Payload
	locations := payload.decode[[]lsp.Location]()!
	assert locations.len == 1
	assert locations[0].uri == 'file:///lib/' + active
	assert locations[0].range.start.character == prefix.len + 11
	id := client.store.id('file:///app/main.v') or {
		return error('missing installed application')
	}
	before := client.store.view(id)!
	warm := client.request('textDocument/definition', params)!
	assert warm.encode() == response.encode()
	mut cold := Client.initialize('{}', source: provider)!
	cold_response := cold.request('textDocument/definition', params)!
	assert cold_response.encode() == response.encode()
	assert client.store.view(id)! == before
}
