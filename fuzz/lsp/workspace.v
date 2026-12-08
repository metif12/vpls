module main

import json2
import modules.project
import modules.lsp
import modules.rpc { Payload }
import modules.server { Silent }
import modules.testkit.protocol { Client }
import modules.text { Position, Range }
import net.urllib
import os
import rand

struct WorkspaceSequence {
	root   string
	uri    string
	main   string
	client &Client
mut:
	version int
	disk    ?string
	overlay ?string
	trace   []string
}

fn WorkspaceSequence.new(seed u32) !WorkspaceSequence {
	directory := 'vpls-sequence-${os.getpid()}-${seed} 中'
	root := os.join_path(os.temp_dir(), directory)
	os.mkdir_all(root + '/left')!
	os.mkdir_all(root + '/right')!
	os.write_file(root + '/v.mod', "Module { name: 'sequence' }")!
	os.mkdir_all(root + '/unrelated')!
	manifest := if rand.intn(2)! == 0 { '' } else { 'invalid manifest' }
	os.write_file(root + '/unrelated/v.mod', manifest)!
	decoy := 'module unrelated\nfn other(sha int, har int, are int, red int) {}'
	os.write_file(root + '/unrelated/item.v', decoy)!

	for name in ['left', 'right'] {
		library := 'module ${name}\npub fn shared() int { return 1 }\n'
		os.write_file(root + '/${name}/library.v', library)!
	}
	main_text := 'module main\nimport left as api\n' +
		'fn main() { println(api.shared()) }\n'
	os.write_file(root + '/main.v', main_text)!
	url := urllib.URL{ scheme: 'file', path: root }
	root_uri := if rand.intn(2)! == 0 { ?string(url.str()) } else { none }
	mut client := Client.workspace(root_uri)!
	mut sequence := WorkspaceSequence{
		root:   root
		uri:    url.str() + '/unsaved.v'
		main:   main_text
		client: client
		trace:  [
			'root=${root}',
			'workspace=${root_uri != none}',
		]
	}
	sequence.open_document(url.str() + '/main.v', main_text)!
	if rand.intn(2)! == 0 {
		sequence.verify()!
	}
	if root_uri != none && rand.intn(2)! == 0 {
		os.mkdir_all(root + '/unindexed')!
		sequence = WorkspaceSequence{
			...sequence
			uri: url.str() + '/unindexed/unsaved.v'
		}
	}
	return sequence
}

fn (mut s WorkspaceSequence) open_document(uri string, content string) ! {
	s.version++
	encoded := json2.encode(content)
	params := '{"textDocument":{"uri":${json2.encode(uri)},' +
		'"languageId":"v","version":${s.version},"text":${encoded}}}'
	action := s.client.notify('textDocument/didOpen', params)!
	assert action is Silent
}

fn (mut s WorkspaceSequence) step(action WorkspaceAction) ! {
	s.trace << action.str()
	match action {
		.open { s.open()! }
		.edit { s.edit()! }
		.save { s.save()! }
		.close { s.close()! }
		.delete { s.delete()! }
		.query {}
	}
}

fn (mut s WorkspaceSequence) open() ! {
	if s.overlay != none {
		return
	}
	content := s.disk or { s.content()! }
	s.open_document(s.uri, content)!
	s.overlay = content
}

fn (mut s WorkspaceSequence) edit() ! {
	if s.overlay == none {
		return
	}
	s.version++
	content := s.content()!
	changes := '[{"text":${json2.encode(content)}}]'
	params := '{"textDocument":{"uri":${json2.encode(s.uri)},' +
		'"version":${s.version}},"contentChanges":${changes}}'
	action := s.client.notify('textDocument/didChange', params)!
	assert action is Silent
	s.overlay = content
}

fn (mut s WorkspaceSequence) save() ! {
	content := s.overlay or { return }
	path := project.LocalPath.from_uri(s.uri)!
	os.write_file(path, content)!
	kind := if s.disk == none { 1 } else { 2 }
	s.disk = content
	if rand.intn(2)! == 0 { return s.watch(kind) }
	document := lsp.DocumentIdentifier{s.uri}
	params := json2.encode(lsp.DocumentParams{document})
	assert s.client.notify('textDocument/didSave', params)! is Silent
}

fn (mut s WorkspaceSequence) close() ! {
	if s.overlay == none {
		return
	}
	params := '{"textDocument":{"uri":${json2.encode(s.uri)}}}'
	action := s.client.notify('textDocument/didClose', params)!
	assert action is Silent
	s.overlay = none
}

fn (mut s WorkspaceSequence) delete() ! {
	if s.disk == none {
		return
	}
	os.rm(project.LocalPath.from_uri(s.uri)!)!
	s.disk = none
	s.watch(3)!
}

fn (mut s WorkspaceSequence) watch(kind int) ! {
	uri := json2.encode(s.uri)
	params := '{"changes":[{"uri":${uri},"type":${kind}}]}'
	action := s.client.notify('workspace/didChangeWatchedFiles', params)!
	assert action is Silent
}

fn (s &WorkspaceSequence) content() !string {
	dependency := if rand.intn(2)! == 0 { 'left' } else { 'right' }
	prefix := '// 中😀\n'.repeat(rand.intn(3)!)
	padding := '/* 中😀 */ '.repeat(rand.intn(3)!)
	alias := if rand.intn(2)! == 0 { 'api' } else { 'renamed' }
	return prefix + 'import ${dependency} as ${alias}\n' +
		'fn consumer() { ${padding}println(${alias}.shared()) }\n'
}

fn (s &WorkspaceSequence) location(uri string, content string) !lsp.Location {
	start := content.index('shared') or { return error('missing oracle name') }
	prefix := content[..start]
	line := prefix.count('\n')
	mut column := 0
	for value in prefix.all_after_last('\n').runes() {
		column += 1 + int(value > 0xffff)
	}
	begin := Position{line, column}
	end := Position{line, column + 'shared'.len}
	return lsp.Location{uri, Range{begin, end}}
}

fn (mut s WorkspaceSequence) verify_definition(uri string,
	content string, target lsp.Location) ! {
	site := s.location(uri, content)!
	position := json2.encode(site.range.start)
	params := '{"textDocument":{"uri":${json2.encode(uri)}},' +
		'"position":${position}}'
	response := s.client.request('textDocument/definition', params)!
	actual := (response.outcome as Payload).decode[[]lsp.Location]() or {
		return error('${s.trace}: ${uri}: ${err}')
	}
	if json2.encode(actual) == json2.encode([target]) {
		return
	}
	return WorkspaceFailure{
		kind:   .definition
		detail: '${s.trace}: definition ${json2.encode(actual)}'
	}
}

fn (mut s WorkspaceSequence) verify_references(target lsp.Location,
	expected []lsp.Location) ! {
	uri := json2.encode(target.uri)
	position := json2.encode(target.range.start)
	params := '{"textDocument":{"uri":${uri}},"position":${position},' +
		'"context":{"includeDeclaration":true}}'
	response := s.client.request('textDocument/references', params)!
	actual := (response.outcome as Payload).decode[[]lsp.Location]()!
	if actual.len == expected.len && expected.all(it in actual) {
		return
	}
	return WorkspaceFailure{
		kind:   .references
		detail: '${s.trace}: references ${json2.encode(actual)}'
	}
}

fn (mut s WorkspaceSequence) verify() ! {
	root_url := urllib.URL{ scheme: 'file', path: s.root }
	root := root_url.str()
	library := 'module left\npub fn shared() int { return 1 }\n'
	left := s.location(root + '/left/library.v', library)!
	right := s.location(root + '/right/library.v', library)!
	main_site := s.location(root + '/main.v', s.main)!
	mut left_sites := [left, main_site]
	mut right_sites := [right]
	current := s.overlay or { s.disk or { '' } }
	if current.len > 0 {
		site := s.location(s.uri, current)!
		local := os.dir(s.uri) == root
		if current.contains('import left') && local {
			left_sites << site
		}
		if current.contains('import right') {
			right_sites << site
		}
	}
	if rand.intn(2)! == 0 {
		s.verify_references(main_site, left_sites)!
	}
	if current.len > 0 {
		targets := [left, right]!
		target := targets[int(current.contains('import right'))]
		s.verify_definition(s.uri, current, target)!
	}
	s.verify_definition(main_site.uri, s.main, left)!
	s.verify_references(main_site, left_sites)!
	if right_sites.len > 1 {
		s.verify_references(right_sites[1], right_sites)!
	}
}

enum WorkspaceAction {
	open
	edit
	save
	close
	delete
	query
}

enum WorkspaceFailureKind {
	definition
	references
}

struct WorkspaceFailure {
	kind   WorkspaceFailureKind
	detail string
}

fn (e WorkspaceFailure) msg() string {
	return e.detail
}

fn (e WorkspaceFailure) code() int {
	return int(e.kind)
}

fn WorkspaceFailure.same(first IError, second IError) bool {
	if first is WorkspaceFailure && second is WorkspaceFailure {
		return first.kind == second.kind
	}
	return first.msg() == second.msg()
}

struct WorkspacePlan {
	seed     u32
	actions  []WorkspaceAction
	choices  []u32
	selected []int
}

fn WorkspacePlan.new() WorkspacePlan {
	mut actions := [WorkspaceAction.open, .edit, .save, .edit]
	actions << [WorkspaceAction.close, .open, .delete, .close]
	available := [WorkspaceAction.open, .edit, .save, .close, .delete, .query]
	for _ in 0 .. 12 {
		actions << available[rand.intn(available.len) or { 0 }]
	}
	choices := []u32{len: actions.len, init: rand.u32()}
	selected := []int{len: actions.len, init: index}
	return WorkspacePlan{rand.u32(), actions, choices, selected}
}

fn (p WorkspacePlan) run() ! {
	rand.seed([p.seed, p.seed >> 16])
	mut sequence := WorkspaceSequence.new(p.seed)!
	defer { os.rmdir_all(sequence.root) or { panic(err) } }
	for index in p.selected {
		seed := p.choices[index]
		rand.seed([seed, seed >> 16])
		sequence.step(p.actions[index])!
		sequence.verify()!
	}
	sequence.close()!
	main_url := urllib.URL{ scheme: 'file', path: sequence.root + '/main.v' }
	document := lsp.DocumentIdentifier{main_url.str()}
	params := json2.encode(lsp.DocumentParams{document})
	sequence.trace << 'close main'
	sequence.client.notify('textDocument/didClose', params)!
	sequence.verify()!
}

fn (p WorkspacePlan) shrink(failure IError) WorkspacePlan {
	mut smallest := p
	mut width := int_max(1, p.selected.len / 2)
	mut start := 0
	for width > 0 {
		if start >= smallest.selected.len {
			width /= 2
			start = 0
			continue
		}
		next := smallest.without(start, width)
		mut reproduced := false
		next.run() or { reproduced = WorkspaceFailure.same(failure, err) }
		if reproduced {
			smallest = next
			continue
		}
		start += width
	}
	return smallest
}

fn (p WorkspacePlan) without(start int, width int) WorkspacePlan {
	end := int_min(p.selected.len, start + width)
	mut selected := p.selected[..start].clone()
	selected << p.selected[end..]
	return WorkspacePlan{ ...p, selected: selected }
}

fn WorkspacePlan.exercise() ! {
	plan := WorkspacePlan.new()
	plan.run() or {
		original := err.msg()
		minimal := plan.shrink(err)
		name := 'vpls-workspace-${os.getpid()}.json'
		path := os.join_path(os.temp_dir(), name)
		os.write_file(path, json2.encode(minimal))!
		return error('${original}\nReplay: fuzz --replay-workspace ${path}')
	}
}
