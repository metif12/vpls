module hir

import modules.ast { Binding, Children, Function }
import modules.syntax { Element }

fn (mut l BodyLowering) closure(node Element, parent ScopeId) {
	function := Function.cast(node) or { return }
	block := node.lookup(.block) or { return }
	scope := l.scope(parent, .isolated)
	if captures := node.lookup(.closure_bindings) {
		l.capture_list(captures, parent, scope)
	}
	for parameter in function.parameters() {
		l.declarations(parameter.syntax, .parameter, scope)
	}
	frame := BodyFrame.region(block, scope)
	l.enqueue(frame)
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
	l.references << Reference{name, parent}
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
