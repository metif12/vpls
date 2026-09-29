module main

import modules.lsp
import modules.project { BuildConfig, Directory }
import modules.rpc { Payload }
import modules.testkit.editor { Client }
import modules.testkit.filesystem { Memory }
import rand

fn Campaign.workspaces() ! {
	targets := [project.OperatingSystem.linux, .windows]
	target := targets[rand.intn(targets.len)!]
	feature := rand.intn(2)! == 0
	defines := if feature { ['feature'] } else { []string{} }
	config := BuildConfig.new(target, .amd64, defines: defines)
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
	feature_file := if feature {
		'feature_d_feature.v'
	} else {
		'feature_notd_feature.v'
	}
	expected := [feature_file, active]
	assert config.select(shuffled) == expected
	assert config.select(expected) == expected
	tests := BuildConfig.new(target, .amd64, kind: .test)
	assert tests.select(shuffled) == ['item_test.v']
	mutated := Campaign.mutate(active.bytes())!.bytestr()
	selected := config.select([mutated])
	assert config.select(selected) == selected
	prefix := '/* x */ '.repeat(rand.intn(8)!)
	content := prefix + 'pub struct Item {}'
	listing := {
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
	directories := [Directory{'app', '/app'}, Directory{'lib', '/lib'}]
	mut client := Client.start('utf-16')!
	client.session.load_workspace(fs, config, directories)!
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
	client.session.load_workspace(fs, config, directories)!
	assert client.store.view(id)! == before
	warm := client.request('textDocument/definition', params)!
	assert warm.encode() == response.encode()
	mut cold := Client.start('utf-16')!
	cold.session.load_workspace(fs, config, directories)!
	cold_response := cold.request('textDocument/definition', params)!
	assert cold_response.encode() == response.encode()
	fs.failures['/lib/' + active] = true
	if _ := client.session.load_workspace(fs, config, directories) {
		assert false
	}
	assert client.store.view(id)! == before
	fs.failures.clear()
	fs.directories['/lib'] = ['item_default.v']
	client.session.load_workspace(fs, config, directories)!
	updated := client.request('textDocument/definition', params)!
	updated_payload := updated.outcome as Payload
	fallback := updated_payload.decode[[]lsp.Location]()!
	assert fallback[0].uri == 'file:///lib/item_default.v'
}
