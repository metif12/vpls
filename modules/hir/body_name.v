module hir

import modules.ast { ArrayEntry, Children }
import modules.syntax { Element, Walk }

fn (mut l BodyLowering) parameters(node Element, scope ScopeId) {
	list := node.lookup(.generic_parameters) or { return }
	mut tokens := list.children()
	for {
		token := tokens.token() or { break }
		if token.token != .identifier {
			continue
		}
		span := Span{token.start, token.end}
		l.declare(token.text(), span, .type_parameter, scope)
	}
}

fn (mut l BodyLowering) reference(node Element, scope ScopeId,
	kind ReferenceKind) {
	mut tokens := node.children()
	first := tokens.token() or { return }
	mut token := first
	mut qualifier := ''
	if dot := tokens.token() {
		if dot.token != .dot || first.token != .identifier {
			return
		}
		token = tokens.token() or { return }
		qualifier = first.text().trim_string_left('@')
	}
	if token.token != .identifier || tokens.token() != none {
		return
	}
	name := token.text().trim_string_left('@')
	if name == '_' {
		return
	}
	id := ReferenceId{l.references.len}
	span := Span{token.start, token.end}
	l.references << Reference{name, scope, qualifier, kind}
	l.reference_sites << NameSite[ReferenceId]{id, span}
}

fn (mut l BodyLowering) member(node Element, scope ScopeId,
	kind ReferenceKind) {
	mut children := node.children()
	receiver := children.node() or { return }
	frame := BodyFrame{ scope: scope, walk: Walk.single(receiver) }
	l.enqueue(frame)
	if receiver.kind != .name {
		return
	}
	mut names := receiver.children()
	qualifier := names.token() or { return }
	dot := children.token() or { return }
	name := children.token() or { return }
	valid := qualifier.token == .identifier && dot.token == .dot
	if !valid || name.token != .identifier || children.node() != none {
		return
	}
	id := ReferenceId{l.references.len}
	span := Span{name.start, name.end}
	l.references << Reference{
		name:      name.text().trim_string_left('@')
		scope:     scope
		qualifier: qualifier.text().trim_string_left('@')
		kind:      kind
	}
	l.reference_sites << NameSite[ReferenceId]{id, span}
}

fn (mut l BodyLowering) array(node Element, scope ScopeId) {
	start := l.frames.len
	frame := BodyFrame{ scope: scope, walk: node.prefix(.construction_body) }
	l.enqueue(frame)
	fields := node.lookup(.construction_body) or { return }
	for entry in Children.new[ArrayEntry](fields) {
		l.array_entry(entry, scope)
	}
	l.reverse_pending(start)
}

fn (mut l BodyLowering) array_entry(entry ArrayEntry, parent ScopeId) {
	scope := match entry.kind {
		.dimension { parent }
		.element { l.scope(parent, .inherit) }
	}
	if entry.kind == .element {
		l.locals << Local{'index', scope, l.references.len, .implicit}
	}
	frame := BodyFrame{ scope: scope, walk: entry.values }
	l.enqueue(frame)
}

fn (mut l BodyLowering) builtin(node Element, scope ScopeId) {
	mut children := node.children()
	keyword := children.token() or { return }
	walk := if keyword.token == .kw_offsetof {
		node.prefix(.name)
	} else {
		children
	}
	frame := BodyFrame{ scope: scope, walk: walk }
	l.enqueue(frame)
}

fn (mut l BodyLowering) type_declaration(node Element, parent ScopeId) {
	l.declarations(node, .type_name, parent)
	boundary := match node.kind {
		.type_declaration { ScopeBoundary.inherit }
		else { ScopeBoundary.isolated }
	}
	scope := l.scope(parent, boundary)
	l.parameters(node, scope)
	l.children(node, scope, .value)
}

fn (mut l BodyLowering) aggregate(node Element, parent ScopeId) {
	scope := l.scope(parent, .isolated)
	l.children(node, scope, .value)
}
