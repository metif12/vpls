module main

import modules.ast { Children }
import modules.hir { TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.testkit.semantic { TypeModel }
import os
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
			0, 1, 2 { 1 }
			5 { 3 }
			else { 2 }
		}
	}
	parsed := Parse.type_expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, source
	mut roots := Children.new[ast.TypeRef](parsed.tree.root())
	typ := roots.next() or { return error('generated type has no root') }
	model := TypeModel{typ.syntax}
	assert model.verify(TypeRefs.lower(typ)) == count, source
	mutated := Campaign.mutate(source.bytes())!.bytestr()
	recovered := Parse.type_expression(Lexed.new(mutated))!
	TypeModel.tree(recovered.tree)
}

fn Campaign.type_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut roots := 0
	mut nodes := 0
	for path in paths {
		parsed := Parse.file(Lexed.new(os.read_file(path)!))!
		file_roots, file_nodes := TypeModel.tree(parsed.tree)
		roots += file_roots
		nodes += file_nodes
		println('file\t${path}\t${file_roots}\t${file_nodes}')
	}
	println('files=${paths.len}; roots=${roots}; nodes=${nodes}')
}
