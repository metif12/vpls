module main

import modules.ast { Function }
import modules.hir { TypeOperand, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeContext, World }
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
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, source
	node := parsed.tree.root().lookup(.function_declaration) or {
		return error('generated function is missing')
	}
	function := Function.cast(node) or { return error('missing function view') }
	refs := TypeRefs.lower(function)
	TypeModel{node}.verify(refs)
	mut operands := []TypeOperand{}
	for operand in refs.operands(refs.root()) {
		operands << operand
	}
	offset := if method { 1 } else { 0 }
	assert operands.len == offset + count + 2
	if method {
		assert operands[0].role == .receiver_type
	}
	first := operands[offset]
	assert first.role == .parameter_type
	assert (refs.get(first.typ).kind == .modified) == mutable
	for slot in offset .. offset + count {
		assert operands[slot] == first
	}
	flag := operands[offset + count]
	assert flag.role == .parameter_type
	assert refs.get(flag.typ).text == 'bool'
	assert operands.last().role == .return_type
	index := Campaign.resolve_index(1, source)!
	world := World.new([ModuleInput{'input', [index]}])!
	context := TypeContext.from(index, index.ids.last())!
	bindings := world.bind_types(context, refs)
	assert bindings.parameters.len() == if method { 3 } else { 2 }
	assert bindings.names.len() == if method { 1 } else { 0 }
	assert bindings.builtins.len() == 1
	assert bindings.deferred.len() == 0
	mutated := Campaign.mutate(source.bytes())!.bytestr()
	recovered := Parse.file(Lexed.new(mutated))!
	TypeModel.signatures(recovered.tree)
}

fn Campaign.signature_corpus(directory string) ! {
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
		file_roots, file_nodes := TypeModel.signatures(parsed.tree)
		roots += file_roots
		nodes += file_nodes
		println('file\t${path}\t${file_roots}\t${file_nodes}')
	}
	println('files=${paths.len}; signatures=${roots}; nodes=${nodes}')
}
