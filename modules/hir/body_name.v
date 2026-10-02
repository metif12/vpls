module hir

import modules.ast { ArrayEntry, Children, NamePath, NominalHead }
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
	path := NamePath.cast(node) or { return }
	l.path(path, scope, kind)
}

fn (mut l BodyLowering) path(path NamePath, scope ScopeId,
	kind ReferenceKind) ReferenceId {
	mut receiver := l.path_part(path.root, scope, kind, none)
	mut tail := path.tail
	for {
		tail.token() or { break }
		name := tail.token() or { break }
		receiver = l.path_part(name, scope, kind, receiver)
	}
	return receiver
}

fn (mut l BodyLowering) path_part(token Element, scope ScopeId,
	kind ReferenceKind, receiver ?ReferenceId) ReferenceId {
	id := ReferenceId{l.references.len}
	name := token.text().trim_string_left('@')
	span := Span{token.start, token.end}
	l.references << Reference{name, scope, kind, receiver}
	if kind != .signature_type {
		l.reference_sites << NameSite[ReferenceId]{id, span}
	}
	return id
}

fn (mut l BodyLowering) member(node Element, scope ScopeId,
	kind ReferenceKind) {
	if path := NamePath.cast(node) {
		l.path(path, scope, kind)
		return
	}
	mut children := node.children()
	mut receiver := children.node() or { return }
	for receiver.kind == .member_expression {
		mut inner := receiver.children()
		receiver = inner.node() or { return }
	}
	frame := BodyFrame.region(receiver, scope)
	l.enqueue(frame)
}

fn (mut l BodyLowering) array(node Element, scope ScopeId) {
	start := l.frames.len
	frame := BodyFrame{
		scope: scope
		walk:  node.prefix(.construction_body)
	}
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
	if keyword.token != .kw_offsetof {
		l.children(node, scope, .value)
		return
	}
	typ := children.node() or { return }
	head := NominalHead.cast(typ) or {
		frame := BodyFrame.region(typ, scope)
		l.enqueue(frame)
		return
	}
	receiver := l.nominal(head, scope)
	field := children.node() or { return }
	mut tokens := field.children()
	name := tokens.token() or { return }
	valid := name.token == .identifier || name.token.is_keyword()
	if valid && tokens.token() == none {
		l.path_part(name, scope, .layout_field, receiver)
	}
}

fn (mut l BodyLowering) nominal(head NominalHead, scope ScopeId) ReferenceId {
	receiver := l.path(head.path, scope, .type_name)
	walk := head.arguments or { return receiver }
	frame := BodyFrame{
		scope: scope
		role:  .type_name
		walk:  walk
	}
	l.enqueue(frame)
	return receiver
}

fn (mut l BodyLowering) type_declaration(node Element, parent ScopeId) {
	l.declarations(node, .type_name, parent, none)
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
