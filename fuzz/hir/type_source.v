module main

import modules.project { Module }
import modules.hir { Index, Registry, Span, Region }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.resolve { SourceBindings, World }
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

fn (s &TypeSourceSample) verify(source &Region, bound &SourceBindings,
	library &Index, offset int) {
	span := s.names[offset] or { panic('missing expected name') }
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

fn TypeSourceSample.observe(refs hir.HeaderRefs, mut observed map[int]Span) {
	for site in refs.sites {
		span := site.selection
		for offset in span.start .. span.end {
			observed[offset] = span
		}
	}
}

fn Campaign.type_sources() ! {
	mut sample := TypeSourceSample{}
	for slot in 0 .. rand.intn(8)! + 1 {
		sample.declaration(slot)!
	}
	parsed := EntryPoint.file.source(sample.content)!
	assert parsed.diagnostics.len == 0, sample.content
	mut registry := Registry{ file: FileId(2) }
	source := registry.source(parsed.tree)!
	TypeSourceModel{parsed.tree}.verify(source)
	library := Campaign.resolve_index(1, type_source_library)!
	inputs := [
		Module[&hir.Index]{'app', [source.index]},
		Module[&hir.Index]{'lib', [library]},
	]
	world := World.new(inputs, none)!
	bound := world.bind_source(source)!
	mut observed := map[int]Span{}
	for fragment in source.fragments {
		TypeSourceSample.observe(fragment.references, mut observed)
	}

	assert observed == sample.names
	for offset, _ in sample.names {
		sample.verify(source, bound, library, offset)
	}
	mutated := Campaign.mutate(sample.content)!
	recovered := EntryPoint.file.source(mutated)!
	TypeSourceModel{recovered.tree}.verify(registry.source(recovered.tree)!)
}

fn (paths Corpus) type_sources() ! {
	mut names := 0
	for path in paths {
		parsed := EntryPoint.file.source(os.read_file(path)!)!
		mut registry := Registry{ file: FileId(1) }
		source := registry.source(parsed.tree)!
		count := TypeSourceModel{parsed.tree}.verify(source)
		names += count
		println('file\t${path}\t${count}')
	}
	println('files=${paths.len}; names=${names}')
}
