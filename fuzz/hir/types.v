module main

import modules.ast { Children }
import modules.hir { HeaderRefs }
import modules.parser { EntryPoint }
import modules.testkit.semantic { TypeModel }
import rand

fn Campaign.type_references() ! {
	mut source := 'Item'
	mut count := 1
	depth := rand.intn(16)! + 1
	for _ in 0 .. depth {
		choice := rand.intn(8)!
		source = match choice {
			0 { '[]' + source }
			1 { '& ' + source }
			2 { '?' + source }
			3 { 'Box[' + source + ']' }
			4 { 'map[string]' + source }
			5 { 'fn(value ' + source + ') !bool' }
			6 { '[n + 1]' + source }
			else { 'fn(mut state ' + source + ')' }
		}
		count += match choice {
			3, 4, 5 { 1 }
			else { 0 }
		}
	}
	parsed := EntryPoint.type_expression.source(source)!
	assert parsed.diagnostics.len == 0, source
	mut roots := Children.new[ast.TypeRef](parsed.tree.root())
	typ := roots.next() or { return error('generated type has no root') }
	model := TypeModel{typ.syntax}
	assert model.verify(HeaderRefs.lower(typ)) == count, source
	mutated := Campaign.mutate(source)!
	recovered := EntryPoint.type_expression.source(mutated)!
	TypeModel.tree(recovered.tree)
}
