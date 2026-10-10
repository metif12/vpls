module hir

import modules.lexer { Identifier }
import modules.ast { Function, NamePath, NominalHead, Parameter }
import modules.syntax { Element, Walk }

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
		origin := ValueOrigin{ reference: receiver }
		receiver = l.path_part(name, scope, kind, origin)
	}
	return receiver
}

fn (mut l BodyLowering) path_part(token Element, scope ScopeId,
	kind ReferenceKind, receiver ?ValueOrigin) ReferenceId {
	id := ReferenceId{l.references.len}
	name := Identifier.unescape(token.text())
	span := Span{token.start, token.end}
	l.references << Reference{name, scope, kind, receiver}
	if kind != .signature_type {
		l.reference_sites << NameSite[ReferenceId]{id, span}
	}
	return id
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
		origin := ValueOrigin{ reference: receiver }
		l.path_part(name, scope, .layout_field, origin)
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

fn (mut l BodyLowering) type_value(typ ShapedType,
	scope ScopeId) ValueOrigin {
	reference := l.path(typ.head.path, scope, .signature_type)
	l.annotations << TypeAnnotation{reference, typ.shape}
	return l.project(ValueOrigin{ reference: reference }, .typed)
}

fn (mut l BodyLowering) parameters(node Element, scope ScopeId) {
	list := node.lookup(.generic_parameters) or { return }
	mut tokens := list.children()
	for {
		token := tokens.token() or { break }
		if token.token != .identifier { continue }
		span := Span{token.start, token.end}
		origin := LocalOrigin{span, span}
		l.declare(token.text(), origin, .type_parameter, scope)
	}
}

fn (mut l BodyLowering) arguments(function Function,
	signature ScopeId, scope ScopeId) {
	mut types := []?ValueOrigin{}
	if receiver := function.receiver() {
		types << l.parameter_type(receiver, signature)
	}
	for parameter in function.parameters() {
		types << l.parameter_type(parameter, signature)
	}
	mut index := 0
	if receiver := function.receiver() {
		l.declarations(receiver.syntax, .receiver, scope, types[index])
		index++
	}
	for parameter in function.parameters() {
		l.declarations(parameter.syntax, .parameter, scope, types[index])
		index++
	}
}

fn (mut l BodyLowering) parameter_type(parameter Parameter,
	scope ScopeId) ?ValueOrigin {
	typ := ShapedType.lower(parameter.typ()?, .nominal)?
	return l.type_value(typ, scope)
}
