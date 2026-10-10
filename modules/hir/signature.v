module hir

import modules.ast { Function, StaticMethod }
import modules.syntax { Element, Walk }
import strings

struct Signature {
mut:
	bytes strings.Builder
}

struct SignatureWalk {
	surface bool
mut:
	walk Walk
}

fn Signature.receiver(node Element) string {
	if StaticMethod.cast(node) != none {
		name := node.lookup(.declaration_name) or { return '' }
		return Signature.encode(name, false)
	}
	function := Function.cast(node) or { return '' }
	parameter := function.receiver() or { return '' }
	typ := parameter.typ() or { return '' }
	return Signature.encode(typ.syntax, false)
}

fn Signature.encode(node Element, surface bool) string {
	mut signature := Signature{strings.new_builder(64)}
	signature.bytes.write_u8(u8(node.kind))
	mut stack := [SignatureWalk{surface, node.children()}]
	body := node.kind in [.function_declaration, .foreign_function]
	for stack.len > 0 {
		signature.advance(mut stack, body)
	}
	return signature.bytes.str()
}

fn (mut s Signature) advance(mut stack []SignatureWalk, body bool) {
	last := stack.len - 1
	child := stack[last].walk.next() or {
		stack.delete_last()
		s.bytes.write_u8(2)
		return
	}
	frame := stack[last]
	if child.kind == .token {
		s.token(child)
		return
	}
	if body && stack.len == 1 && child.kind == .block {
		return
	}
	separate := frame.surface && child.kind in item_kinds
	s.bytes.write_u8(if separate { 3 } else { 0 })
	s.bytes.write_u8(u8(child.kind))
	if separate {
		return
	}
	opaque := child.kind in [.block, .function_expression]
	split := frame.surface && !opaque
	stack << SignatureWalk{split, child.children()}
}

fn (mut s Signature) token(token Element) {
	if token.token.is_trivia() || token.token == .eof {
		return
	}
	s.bytes.write_u8(1)
	s.bytes.write_u8(u8(token.token))
	s.number(u64(token.end - token.start))
	token.write_to(mut s.bytes)
}

fn (mut s Signature) number(value u64) {
	mut remaining := value
	for remaining >= 0x80 {
		s.bytes.write_u8(u8(remaining) | 0x80)
		remaining >>= 7
	}
	s.bytes.write_u8(u8(remaining))
}
