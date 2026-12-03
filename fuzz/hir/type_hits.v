module main

import modules.project { Module }
import modules.ast { Function }
import modules.hir { Registry, Span, HeaderRefs }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.testkit.semantic { TypeModel }
import modules.vfs { FileId }
import rand

fn Campaign.type_hits() ! {
	forms := {
		'T':                     'T'
		'int':                   'int'
		'api.Item':              'Item'
		'api. /* Item */ @Item': '@Item'
		'Missing':               'Missing'
		'C.FILE':                'FILE'
		'T.Member':              'Member'
		'typeof(call(Item))':    ''
	}
	choices := forms.keys()
	mut spans := map[int]Span{}
	mut targets := map[int]string{}
	mut source := 'import lib as api\nfn f[T]('
	for slot in 0 .. rand.intn(12)! + 1 {
		if slot > 0 {
			source += ', '
		}
		source += 'left${slot}, right${slot} ' + '[]'.repeat(rand.intn(4)!)
		form := choices[rand.intn(choices.len)!]
		word := forms[form]
		name_offset := form.last_index(word) or { form.len }
		start := source.len + name_offset
		source += form + ' /* Item T 中😀 */ '
		for offset in start .. start + word.len {
			spans[offset] = Span{start, start + word.len}
			targets[offset] = word.trim_string_left('@')
		}
	}
	source += ') { hidden := fn(value BodyType) {} }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0, source
	node := parsed.tree.root().lookup(.function_declaration) or {
		return error('missing generated function')
	}
	function := Function.cast(node) or { return error('missing function view') }
	refs := HeaderRefs.lower(function)
	TypeModel{node}.verify(refs)
	library := Campaign.resolve_index(1, 'pub struct Item {}')!
	mut registry := Registry{ file: FileId(2) }
	semantics := registry.source(parsed.tree)!
	client := semantics.index
	lib := Module[&hir.Index]{'lib', [library]}
	app := Module[&hir.Index]{'app', [client]}
	inputs := [lib, app]
	world := World.new(inputs, none)!
	bindings := world.bind_source(semantics)!
	mut observed := map[int]Span{}
	for site in refs.sites {
		span := site.selection
		for offset in span.start .. span.end { observed[offset] = span }
	}
	assert observed == spans
	owners := {
		'T':    client.id(client.surface.items.len - 1)
		'Item': library.id(0)
	}
	for offset in -1 .. source.len + 1 {
		if offset !in spans { continue }
		owner := owners[targets[offset]] or {
			assert bindings.definition_at(offset) == none
			continue
		}
		link := bindings.definition_at(offset) or { panic('missing link') }
		assert link.source == spans[offset]
		assert link.target.symbol.owner == owner
	}
	mutated := Campaign.mutate(source)!
	recovered := EntryPoint.file.source(mutated)!
	TypeModel.signatures(recovered.tree)
}
