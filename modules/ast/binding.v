module ast

import modules.lexer
import modules.syntax { Element, Kind, Walk }

const binding_kinds = [
	Kind.name,
	.parameter_name,
	.lambda_parameter,
	.closure_binding,
]!

@[noinit]
pub struct Binding {
pub:
	token Element @[required]
}

pub fn Binding.cast(node Element) ?Binding {
	name := if node.kind == .guard_binding {
		node.lookup(.name)?
	} else {
		node
	}
	if name.kind !in binding_kinds {
		return none
	}
	mut tokens := name.children()
	mut token := tokens.token()?
	if token.token == .kw_mut {
		token = tokens.token()?
	}
	if token.token in [.kw_shared, .kw_atomic] {
		token = tokens.token()?
	}
	if token.token != .identifier || tokens.token() != none {
		return none
	}
	return Binding{token}
}

@[noinit]
pub struct Initializer {
pub:
	names  Element @[required]
	values Walk    @[required]
}

pub fn Initializer.cast(node Element) ?Initializer {
	expected := match node.kind {
		.local_declaration, .guard_expression { lexer.Kind.declare }
		.iterator_clause { lexer.Kind.kw_in }
		else { return none }
	}
	mut values := node.children()
	names := values.node()?
	operator := values.token()?
	if operator.token != expected {
		return none
	}
	return Initializer{names, values}
}

pub fn Binding.names(node Element) Children[Binding] {
	walk := match node.kind {
		.expression_list, .guard_bindings, .lambda_parameters {
			node.children()
		}
		else { Walk.single(node) }
	}
	return Children[Binding]{walk}
}
