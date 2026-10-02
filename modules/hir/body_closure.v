module hir

import modules.ast { Binding, Children, Function, Parameter }
import modules.syntax { Element }

fn (mut l BodyLowering) closure(node Element, parent ScopeId) {
	function := Function.cast(node) or { return }
	block := node.lookup(.block) or { return }
	signature_scope := l.scope(parent, .inherit)
	l.parameters(node, signature_scope)
	scope := l.scope(signature_scope, .isolated)
	if captures := node.lookup(.closure_bindings) {
		l.capture_list(captures, parent, scope)
	}
	l.arguments(function, signature_scope, scope)
	signature := BodyFrame{
		scope: signature_scope
		walk:  node.prefix(.block)
	}
	body := BodyFrame.region(block, scope)
	steps := [signature, body]!
	l.schedule(steps)
}

fn (mut l BodyLowering) capture_list(node Element,
	parent ScopeId, scope ScopeId) {
	for binding in Children.new[Binding](node) {
		l.capture(binding, parent, scope)
	}
}

fn (mut l BodyLowering) capture(binding Binding,
	parent ScopeId, scope ScopeId) {
	token := binding.token
	name := token.text().trim_string_left('@')
	if name == '_' {
		return
	}
	reference := ReferenceId{l.references.len}
	span := Span{token.start, token.end}
	l.references << Reference{ name: name, scope: parent, kind: .capture }
	l.reference_sites << NameSite[ReferenceId]{reference, span}
	id := LocalId{l.locals.len}
	l.locals << Local{name, scope, l.references.len, .capture}
	l.captures.insert(id, reference)
}

fn (mut l BodyLowering) lambda(node Element, parent ScopeId) {
	mut children := node.children()
	parameters := children.seek(.lambda_parameters) or { return }
	scope := l.scope(parent, .inherit)
	l.bindings(parameters, .parameter, scope)
	body := children.node() or { return }
	frame := BodyFrame.region(body, scope)
	l.enqueue(frame)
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
	head := parameter.typ()?.nominal()?
	reference := l.path(head.path, scope, .signature_type)
	return ValueOrigin{reference, .construct}
}
