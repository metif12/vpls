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
		comptime := node.kind in [.comptime_if, .comptime_for, .comptime_block]
		if foreign || incomplete || comptime || opaque_syntax(node.kind) {
			return error('rename requires fully modeled syntax')
		}
		if !node.token.is_binding_name() { continue }
		if !node.matches(name) && !node.matches(escaped) { continue }
		body := t.local.body
		if local := body.local_sites.at(node.start) {
			if body.local(local.id).kind != .pattern { continue }
			return error('rename requires a verified variant binding')
		}
		if body.reference_sites.at(node.start) == none {
			return error('name occurs outside modeled local bindings')
		}
	}
}
