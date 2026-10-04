module main

import modules.ast { Function }
import modules.hir { Span, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeContext, World }
import modules.testkit.semantic { TypeModel }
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
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, source
	node := parsed.tree.root().lookup(.function_declaration) or {
		return error('missing generated function')
	}
	function := Function.cast(node) or { return error('missing function view') }
	refs := TypeRefs.lower(function)
	TypeModel{node}.verify(refs)
	library := Campaign.resolve_index(1, 'pub struct Item {}')!
	client := Campaign.resolve_index(2, source)!
	inputs := [ModuleInput{'lib', [library]}, ModuleInput{'app', [client]}]
	world := World.new(inputs)!
	context := TypeContext.from(client, client.ids.last())!
	bindings := world.bind_types(context, refs)
	owners := {
		'T':    client.ids.last()
		'Item': library.ids[0]
	}
	for offset in -1 .. source.len + 1 {
		hit := refs.name_at(offset)
		if span := spans[offset] {
			assert (hit or { panic('missing name') }).selection == span
		} else {
			assert hit == none
		}
		owner := owners[targets[offset]] or {
			assert bindings.definition_at(offset) == none
			continue
		}
		link := bindings.definition_at(offset) or { panic('missing link') }
		assert link.source == spans[offset]
		assert link.target.symbol.owner == owner
	}
	mutated := Campaign.mutate(source.bytes())!.bytestr()
	recovered := Parse.file(Lexed.new(mutated))!
	TypeModel.signatures(recovered.tree)
}
