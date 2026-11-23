module main

import modules.lexer { Kind, Lexed }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }
import os

fn test_lexing_snapshots_across_unicode_edits_and_close() {
	mut store := &Store{}
	uri := 'file:///main.v'
	store.set_disk(uri, 'module disk')!
	source := "module main\r\nfn main() { println('😀 \${x}') }"
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	original := Lexed.new(before.text.content)
	assert original.diagnostics.len == 0
	range := Range{Position{1, 26}, Position{1, 27}}
	store.change(uri, 2, [Edit{range, 'value'}], .utf16)!
	after := store.view(id)!
	updated := Lexed.new(after.text.content)
	assert updated.diagnostics.len == 0
	assert after.text.content == source.replace('x', 'value')
	mut last := updated.token(0)
	for index, kind in updated.kinds {
		if kind == .identifier {
			last = updated.token(index)
		}
	}
	assert updated.source[last.start..last.end] == 'value'
	assert after.text.position(last.start, .utf16)! == Position{1, 26}
	assert after.text.position(last.end, .utf16)! == Position{1, 31}
	store.close(uri)!
	assert store.view(id)!.text.content == 'module disk'
	assert original.source == source
	assert updated.source == source.replace('x', 'value')
	assert original.kinds == Lexed.new(source).kinds
}

fn test_incomplete_document_can_be_completed_without_changing_old_tokens() {
	mut store := &Store{}
	uri := 'untitled:syntax'
	id := store.open(uri, 1, "fn f() { println('hello \${name")!
	incomplete := Lexed.new(store.view(id)!.text.content)
	assert incomplete.diagnostics.len == 2
	end := Position{0, incomplete.source.len}
	edit := Edit{Range{end, end}, "}') }"}
	store.change(uri, 2, [edit], .utf8)!
	completed := Lexed.new(store.view(id)!.text.content)
	assert completed.diagnostics.len == 0
	assert completed.kinds.filter(it == Kind.interpolation_end).len == 1
	assert incomplete.diagnostics.len == 2
	eof := incomplete.token(incomplete.kinds.len - 1)
	assert eof.start == incomplete.source.len
	assert completed.source == incomplete.source + "}') }"
}

fn test_project_sources_have_no_lexical_errors() {
	mut files := [os.join_path(@VMODROOT, 'main.v')]
	for directory in ['modules', 'tests', 'fuzz', 'bench'] {
		files << os.walk_ext(os.join_path(@VMODROOT, directory), '.v')
	}
	for path in files {
		source := os.read_file(path)!
		lexed := Lexed.new(source)
		assert lexed.diagnostics.len == 0, path
	}
}
