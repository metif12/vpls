module main

import modules.project { Module }
import modules.ast { Function }
import modules.hir { Registry, HeaderRefs }
import modules.vfs { FileId }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.testkit.semantic { TypeModel }
import os
import rand

fn Campaign.signatures() ! {
	count := rand.intn(12)! + 1
	mut names := []string{cap: count}
	for slot in 0 .. count {
		names << 'value${slot}'
	}
	mutable := rand.intn(2)! == 0
	method := rand.intn(2)! == 0
	modifier := if mutable { 'mut ' } else { '' }
	receiver := if method { '(box Box[T]) ' } else { '' }
	depth := rand.intn(8)!
	typ := '[]'.repeat(depth) + 'T'
	group := modifier + names.join(', ') + ' ' + typ
	source := 'struct Box[T] {}\nfn ${receiver}apply[T](' + group +
		', flag bool) !T { hidden := fn(value BodyOnly) {} }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0, source
	node := parsed.tree.root().lookup(.function_declaration) or {
		return error('generated function is missing')
	}
	function := Function.cast(node) or { return error('missing function view') }
	refs := HeaderRefs.lower(function)
	TypeModel{node}.verify(refs)
	mut expected := ['T', 'bool', 'T']
	if method {
		expected.insert(0, ['Box', 'T'])
	}
	assert refs.sites.len == expected.len
	for slot in 0 .. refs.sites.len {
		assert refs.sites[slot].id == expected[slot]
	}
	mut registry := Registry{ file: FileId(1) }
	semantics := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'input', [semantics.index]}], none)!
	bound := world.bind_source(semantics)!
	for slot, site in refs.sites {
		span := site.selection
		name := refs.sites[slot].id
		if name == 'bool' {
			assert bound.definition_at(span.start) == none
			continue
		}
		link := bound.definition_at(span.start) or {
			return error('missing type link')
		}
		kind := match name {
			'T' { hir.SymbolKind.parameter }
			else { .declaration }
		}
		assert link.target.symbol.kind == kind
	}
	mutated := Campaign.mutate(source)!
	recovered := EntryPoint.file.source(mutated)!
	TypeModel.signatures(recovered.tree)
}

fn (paths Corpus) signatures() ! {
	mut roots := 0
	mut nodes := 0
	for path in paths {
		parsed := EntryPoint.file.source(os.read_file(path)!)!
		file_roots, file_nodes := TypeModel.signatures(parsed.tree)
		roots += file_roots
		nodes += file_nodes
		println('file\t${path}\t${file_roots}\t${file_nodes}')
	}
	println('files=${paths.len}; signatures=${roots}; nodes=${nodes}')
}
