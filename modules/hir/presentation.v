module hir

import modules.syntax { Element }

@[noinit]
pub struct Presentation {
pub:
	prefix        string
	signature     Span
	documentation Span
}

pub fn (s &FileSource) presentation(symbol SymbolId) ?Presentation {
	origin := s.index.origin(symbol.owner)?
	prefix, signature, documentation := match symbol.kind {
		.declaration { '', origin.signature, origin.documentation }
		.parameter {
			span := origin.parameters[symbol.slot] or { return none }
			LocalKind.type_parameter.label(), span, Span{}
		}
		.local { return s.local_presentation(symbol) }
	}
	return Presentation{prefix, signature, documentation}
}

fn (s &FileSource) local_presentation(symbol SymbolId) ?Presentation {
	mut start, mut end := 0, s.bodies.len
	for start < end {
		middle := start + (end - start) / 2
		past := s.bodies[middle].owner < symbol.owner
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == s.bodies.len {
		return none
	}
	body := s.bodies[start]
	if body.owner != symbol.owner {
		return none
	}
	id := LocalId{symbol.slot}
	location := body.definitions.get(id)?
	local := body.body.local(id)
	return Presentation{
		prefix:    local.kind.label()
		signature: location.signature
	}
}

fn Span.signature(node Element) Span {
	mut start := node.end
	mut last := node
	mut children := node.children()
	for child in children {
		if child.kind in [.block, .member_list] {
			break
		}
		if child.kind == .attribute_list {
			continue
		}
		if child.kind == .token && child.token.is_trivia() {
			continue
		}
		start = int_min(start, child.start)
		last = child
	}
	if start == node.end {
		return Span{node.start, node.start}
	}
	mut trailing := last.trivia()
	trivia := trailing.next() or { return Span{start, last.end} }
	return Span{start, trivia.start}
}

fn (mut s Scope) documentation(node Element) {
	if node.kind == .token {
		s.comment(node)
		return
	}
	s.docs = Span{}
	mut trailing := node.trivia()
	for trivia in trailing {
		s.comment(trivia)
	}
}

fn (mut s Scope) comment(node Element) {
	keep := match node.token {
		.whitespace { s.docs.end == 0 || Scope.line_breaks(node) < 2 }
		.line_comment { Scope.starts_line(node) }
		else { false }
	}
	if !keep {
		s.docs = Span{}
		return
	}
	if node.token == .line_comment {
		docs := s.docs
		start := if docs.end > 0 { docs.start } else { node.start }
		s.docs = Span{start, node.end}
	}
}

fn Scope.line_breaks(node Element) int {
	mut count := 0
	for offset in node.start .. node.end {
		count += int(node.tree.source[offset] == `\n`)
	}
	return count
}

fn Scope.starts_line(node Element) bool {
	for offset := node.start - 1; offset >= 0; offset-- {
		match node.tree.source[offset] {
			`\n` { return true }
			` `, `\t`, `\r` {}
			else { return false }
		}
	}
	return true
}

fn (kind LocalKind) label() string {
	return match kind {
		.parameter { 'parameter' }
		.receiver { 'receiver' }
		.variable { 'variable' }
		.iterator { 'iterator' }
		.receive { 'receive binding' }
		.reflection { 'reflection binding' }
		.type_name { 'local type' }
		.type_parameter { 'type parameter' }
		.guard { 'guard binding' }
		.capture { 'capture' }
		.implicit { 'implicit binding' }
	}
}
