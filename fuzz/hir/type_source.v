module main

import modules.hir { Index, Registry, Span, FileSource }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, World }
import modules.testkit.semantic { TypeSourceModel }
import modules.vfs { FileId }
import os
import rand

const type_source_forms = [
	'[]api. /* 中😀 */ @Item',
	'fn(T) T',
	'Box[T]',
	'Missing',
	'C.FILE',
]

const type_source_library = 'pub struct Item {}'

struct TypeSourceSample {
mut:
	content string = 'import lib as api\nstruct Box[T] {}\n'
	names   map[int]Span
}

fn Campaign.type_sources() ! {
	mut sample := TypeSourceSample{}
	for slot in 0 .. rand.intn(8)! + 1 {
		sample.declaration(slot)!
	}
	parsed := Parse.file(Lexed.new(sample.content))!
	assert parsed.diagnostics.len == 0, sample.content
	mut registry := Registry.new(FileId(2))
	source := registry.source(parsed.tree)!
	TypeSourceModel{parsed.tree}.verify(source)
	library := Campaign.resolve_index(1, type_source_library)!
	inputs := [
		ModuleInput{'app', [source.index]},
		ModuleInput{'lib', [library]},
	]
	world := World.new(inputs)!
	for offset in -1 .. sample.content.len + 1 {
		sample.verify(source, world, library, offset)
	}
	mutated := Campaign.mutate(sample.content.bytes())!.bytestr()
	recovered := Parse.file(Lexed.new(mutated))!
	TypeSourceModel{recovered.tree}.verify(registry.source(recovered.tree)!)
}

fn (mut s TypeSourceSample) declaration(slot int) ! {
	templates := [
		'struct Owner${slot}[T] { field # }',
		'interface Owner${slot}[T] { call(x #) # }',
		'fn owner${slot}[T](x #) # { hidden := fn(x Ignore) {} }',
		'fn owner${slot}[T](x struct { inner # }, next #) # {}',
	]
	parts := templates[rand.intn(templates.len)!].split('#')
	for part in parts[..parts.len - 1] {
		s.content += part
		form := type_source_forms[rand.intn(type_source_forms.len)!]
		s.typ(form)
	}
	s.content += parts.last() + '\n'
}

fn (mut s TypeSourceSample) typ(form string) {
	base := s.content.len
	s.content += form
	tokens := Lexed.new(form)
	for slot in 0 .. tokens.kinds.len {
		token := tokens.token(slot)
		span := Span{base + token.start, base + token.end}
		s.name(form[token.start..token.end], span)
	}
}

fn (mut s TypeSourceSample) name(spelling string, span Span) {
	if spelling !in ['@Item', 'T', 'Box', 'Missing', 'FILE'] {
		return
	}
	for offset in span.start .. span.end {
		s.names[offset] = span
	}
}

fn (s &TypeSourceSample) verify(source &FileSource, world &World,
	library &Index, offset int) {
	span := s.names[offset] or {
		assert source.at(offset) == none, '${offset}: ${s.content}'
		return
	}
	fragment := source.at(offset) or { panic('missing fragment') }
	hit := fragment.references.name_at(offset) or { panic('missing name') }
	assert hit.selection == span
	bound := world.bind_at(source, offset) or { panic('missing binding') }
	name := s.content[span.start..span.end].trim_string_left('@')
	if name in ['Missing', 'FILE'] {
		assert bound.definition_at(offset) == none
		return
	}
	link := bound.definition_at(offset) or { panic('missing link') }
	assert link.source == span
	owner := if name == 'Item' { library } else { source.index }
	target := link.target
	origin := owner.origin(target.symbol.owner) or { panic('missing owner') }
	selection := target.selection
	assert origin.range.start <= selection.start
	assert origin.range.end >= selection.end
	content := if name == 'Item' { type_source_library } else { s.content }
	assert content[selection.start..selection.end] == name
	if name == 'T' {
		assert s.content[selection.start - 1] == `[`
	}
}

fn Campaign.type_source_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut names := 0
	for path in paths {
		parsed := Parse.file(Lexed.new(os.read_file(path)!))!
		mut registry := Registry.new(FileId(1))
		source := registry.source(parsed.tree)!
		count := TypeSourceModel{parsed.tree}.verify(source)
		names += count
		println('file\t${path}\t${count}')
	}
	println('files=${paths.len}; names=${names}')
}
