module main

import json2
import modules.project { Membership, Module }
import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.lsp
import modules.rpc { Payload, Response }
import modules.testkit.protocol { Client }
import modules.testkit.semantic { ProjectModel }
import modules.text { Encoding, Range }
import modules.vfs { FileId, Store, View }
import os
import rand

struct DefinitionSample {
	content string
	name    string
	offset  int
}

fn Campaign.project_definitions() ! {
	forms := {
		'T':                        'T'
		'api.Item':                 'Item'
		'api. /* Item 中 */ @Item': '@Item'
		'int':                      'int'
		'Missing':                  'Missing'
		'C.FILE':                   'FILE'
		'api.':                     ''
	}
	choices := forms.keys()
	form := choices[rand.intn(choices.len)!]
	name := forms[form]
	prefix := '/* 中😀 */ '.repeat(rand.intn(4)!)
	header := prefix + 'import lib as api\nfn f[T](x '
	content := header + form + ') {}'
	offset := header.len + (form.last_index(name) or { form.len })
	sample := DefinitionSample{content, name, offset}
	encodings := {
		'utf-8':  Encoding.utf8
		'utf-16': .utf16
		'utf-32': .utf32
	}
	labels := encodings.keys()
	label := labels[rand.intn(labels.len)!]
	caps := '{"general":{"positionEncodings":["${label}"]},' +
		'"textDocument":{"definition":{"linkSupport":true}}}'
	mut client := Client.initialize(caps)!
	library := prefix + 'pub struct Item {}'
	lib := client.store.set_disk('file:///lib.v', library)!
	app := client.store.open('untitled:app', 1, content)!
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	client.session.set_modules(Membership.new(inputs)!)
	view := client.store.view(app)!
	position := view.text.position(offset, encodings[label])!
	params := '{"textDocument":{"uri":"untitled:app"},' +
		'"position":${json2.encode(position)}}'
	before := client.request('textDocument/definition', params)!
	sample.verify(before, view, client.store.view(lib)!, encodings[label])
	empty := Membership.new([]Module[FileId]{})!
	client.session.set_modules(empty)
	client.session.set_modules(Membership.new(inputs)!)
	cold := client.request('textDocument/definition', params)!
	assert cold.encode() == before.encode()
	client.store.set_disk('file:///lib.v', prefix + 'struct Item {}')!
	hidden := client.request('textDocument/definition', params)!
	sample.verify(hidden, view, client.store.view(lib)!, encodings[label])
	mutated := Campaign.mutate(content.bytes())!.bytestr()
	if _ := client.store.set_disk('untitled:mutation', mutated) {
		Campaign.project_text(mutated)!
	}
}

fn (s DefinitionSample) verify(response Response, source View,
	library View, encoding Encoding) {
	payload := response.outcome as Payload
	visible := library.text.content.contains('pub struct')
	parameter := s.name == 'T'
	item := s.name.trim_string_left('@') == 'Item' && visible
	if !parameter && !item {
		assert payload.to_json() == 'null'
		return
	}
	target := if parameter { source } else { library }
	start := if parameter {
		s.content.index('[T]') or { panic('missing parameter') } + 1
	} else {
		library.text.content.index('Item') or { panic('missing item') }
	}
	length := if parameter { 1 } else { 4 }
	begin := target.text.position(start, encoding) or { panic(err) }
	end := target.text.position(start + length, encoding) or { panic(err) }
	selected := Range{begin, end}
	links := payload.decode[[]lsp.LocationLink]() or { panic(err) }
	assert links.len == 1
	link := links[0]
	assert link.target_uri == target.uri
	assert link.target_selection_range == selected
	origin := source.text.position(s.offset, encoding) or { panic(err) }
	assert link.origin_selection_range.start == origin
}

fn Campaign.project_text(content string) !int {
	mut store := Store.new()
	id := store.open('untitled:corpus', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	input := Module[Source]{'corpus', [source]}
	snapshot := Project.new(view.revision, [input])!
	return ProjectModel{snapshot}.verify(source)
}

fn Campaign.project_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut links := 0
	for path in paths {
		count := Campaign.project_text(os.read_file(path)!)!
		links += count
		println('file\t${path}\t${count}')
	}
	println('files=${paths.len}; links=${links}')
}
