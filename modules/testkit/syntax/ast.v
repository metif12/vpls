module syntax

import modules.ast { Function, Name }
import modules.syntax { Tree }

pub struct AstModel {
pub:
	tree &Tree
}

pub fn (m AstModel) verify() int {
	mut walk := m.tree.walk()
	mut functions := 0
	for node in walk {
		if name := Name.cast(node) {
			m.name(name)
		}
		function := Function.cast(node) or { continue }
		m.signature(function)
		functions++
	}
	return functions
}

fn (m AstModel) name(name Name) {
	mut tokens := name.syntax.children()
	mut expected := ''
	mut start := -1
	mut end := 0
	for token in tokens {
		if token.kind != .token || token.token.is_trivia() {
			continue
		}
		if start < 0 {
			start = token.start
		}
		end = token.end
		expected += m.tree.source[token.start..token.end]
	}
	assert name.text() == expected
	assert name.start == start && name.last.end == end
	assert name.syntax.start <= start && start < end
	assert end <= name.syntax.end
	assert voidptr(name.syntax.tree) == voidptr(m.tree)
}

fn (m AstModel) signature(function Function) {
	mut parameters := function.parameters()
	mut list := function.syntax.lookup(.declaration_parameters)
	if list == none {
		list = function.syntax.lookup(.parameter_list)
	}
	container := list or {
		assert parameters.next() == none
		return
	}
	mut expected := container.children()
	for {
		node := expected.seek(.parameter) or { break }
		parameter := parameters.next() or { panic('missing parameter view') }
		assert parameter.syntax.start == node.start
		assert parameter.syntax.end == node.end
		assert voidptr(parameter.syntax.tree) == voidptr(m.tree)
	}
	assert parameters.next() == none
	assert parameters.next() == none
}
