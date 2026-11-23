module analysis

import modules.hir { Span, LocalRename }
import modules.lexer { Identifier }
import modules.syntax { Element }

@[noinit]
pub struct RenameTarget {
	local  LocalRename
	region Element
pub:
	source Source
	range  Span
}

pub fn (t &RenameTarget) edits(name Identifier) ![]Span {
	t.coverage(name.name)!
	t.local.check(name)!
	return t.local.ranges
}

fn (t &RenameTarget) coverage(name string) ! {
	escaped := '@${name}'
	for node in t.region.walk() {
		foreign := node.token == .string_start && node.end - node.start > 1
		incomplete := node.kind in [.error, .missing]
		if foreign || incomplete || opaque_syntax(node.kind) {
			return error('rename requires fully modeled syntax')
		}
		if node.token != .identifier { continue }
		if !node.matches(name) && !node.matches(escaped) { continue }
		body := t.local.body
		if body.local_sites.at(node.start) != none { continue }
		if body.reference_sites.at(node.start) == none {
			return error('name occurs outside modeled local bindings')
		}
	}
}
