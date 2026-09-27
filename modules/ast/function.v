module ast

import modules.syntax { Element, Kind }

@[noinit]
pub struct Function {
pub:
	syntax Element
}

pub fn Function.cast(node Element) ?Function {
	match node.kind {
		.function_declaration, .foreign_function, .interface_method {}
		.function_expression, .function_type {}
		else { return none }
	}
	return Function{node}
}

pub fn (f Function) receiver() ?Parameter {
	node := f.syntax.lookup(.receiver)?
	mut parameters := Children.new[Parameter](node)
	return parameters.next()
}

pub fn (f Function) parameters() Children[Parameter] {
	named := f.syntax.kind in [.function_declaration, .function_expression]
	kind := if named {
		Kind.declaration_parameters
	} else {
		Kind.parameter_list
	}
	mut children := f.syntax.children()
	list := children.seek(kind) or { return Children[Parameter]{children} }
	return Children.new[Parameter](list)
}

@[noinit]
pub struct Parameter {
pub:
	syntax Element
}

pub fn Parameter.cast(node Element) ?Parameter {
	if node.kind != .parameter {
		return none
	}
	return Parameter{node}
}

pub fn (p Parameter) names() Children[Name] {
	return Children.new[Name](p.syntax)
}

pub fn (p Parameter) typ() ?TypeRef {
	mut types := Children.new[TypeRef](p.syntax)
	return types.next()
}
