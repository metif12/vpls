module hir

import modules.syntax { Element }

pub enum ParameterError as u8 {
	incomplete
}

pub type TypeParameters = ParameterError | ParameterList

@[noinit]
pub struct ParameterList {
	values []string
}

const empty_parameters = TypeParameters(ParameterList{})

pub fn (p &ParameterList) len() int {
	return p.values.len
}

pub fn (p &ParameterList) get(index int) string {
	return p.values[index]
}

fn TypeParameters.lower(node Element) (TypeParameters, []Span) {
	mut names := []string{}
	mut origins := []Span{}
	list := node.lookup(.generic_parameters) or {
		return empty_parameters, origins
	}
	mut children := list.walk()
	for child in children {
		if child.kind in [.missing, .error] {
			return ParameterError.incomplete, origins
		}
	}
	children = list.children()
	for child in children {
		if child.kind != .token || child.token != .identifier {
			continue
		}
		names << child.text()
		origins << Span{child.start, child.end}
	}
	if names.len == 0 {
		return empty_parameters, origins
	}
	return ParameterList{names}, origins
}
