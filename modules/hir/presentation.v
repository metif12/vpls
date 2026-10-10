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
	if symbol.kind == .local { return s.local_presentation(symbol) }
	return s.index.presentation(symbol)
}

pub fn (i &Index) presentation(symbol SymbolId) ?Presentation {
	origin := i.origin(symbol.owner)?
	if symbol.kind == .declaration {
		return Presentation{'', origin.signature, origin.documentation}
	}
	if symbol.kind != .parameter { return none }
	signature := origin.parameters[symbol.slot] or { return none }
	prefix := LocalKind.type_parameter.label()
	return Presentation{ prefix: prefix, signature: signature }
}

fn (s &FileSource) local_presentation(symbol SymbolId) ?Presentation {
	site := s.local(symbol)?
	location := site.source.definitions.get(site.id)?
	local := site.source.body.local(site.id)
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
		if child.kind in [.block, .member_list] { break }
		if child.kind == .attribute_list { continue }
		trivia := child.kind == .token && child.token.is_trivia()
		if trivia { continue }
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
