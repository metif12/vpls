module resolve

import modules.lexer { Identifier }
import modules.ast { DeclarationKind }
import modules.hir { DefId, Index, Item, Modifiers }
import modules.syntax { Kind }

pub struct Definition {
pub:
	id        DefId
	kind      DeclarationKind
	modifiers Modifiers
}

pub struct Resolution {
pub mut:
	definitions []Definition
	complete    bool = true
}

struct MemberSelection {
	definition ?&Definition
	rank       MemberRank
}

struct Scope {
mut:
	heads       map[string]int
	definitions []Definition
	links       []int
	complete    bool = true
}

struct Context {
	module    bool = true
	modifiers Modifiers
}

const containers = [
	Kind.global_declaration,
	.global_list,
	.comptime_if,
	.comptime_for,
	.comptime_expression,
	.comptime_block,
	.match_expression,
	.match_body,
	.match_branch,
]!

const conditional_containers = [
	Kind.comptime_if,
	.comptime_for,
	.comptime_expression,
]!

fn (mut s Scope) declare(index &Index, slot int, context Context) {
	if !context.module {
		return
	}
	item := index.surface.items[slot]
	if item.kind == .comptime_for {
		s.complete = false
	}
	if context.modifiers.has(.method) {
		return
	}
	kind := DeclarationKind.from(item.kind) or { return }
	for name in item.names {
		if name == '_' || name.contains('.') {
			continue
		}
		id := DefId{index.ids[slot], name}
		definition := Definition{id, kind, context.modifiers}
		s.definitions << Definition{ ...definition }
	}
}

fn (mut s Scope) index() {
	s.links = []int{len: s.definitions.len}
	for slot := s.definitions.len - 1; slot >= 0; slot-- {
		name := Identifier.unescape(s.definitions[slot].id.name)
		s.links[slot] = s.heads[name]
		s.heads[name] = slot + 1
	}
}

fn (s &Scope) collect(name string, external bool, conditional bool,
	mut result Resolution) {
	result.complete = result.complete && s.complete
	mut cursor := s.heads[name]
	for cursor > 0 {
		index := cursor - 1
		cursor = s.links[index]
		definition := s.definitions[index]
		if external && !definition.modifiers.has(.exported) {
			continue
		}
		base := definition.modifiers
		flags := if conditional { base | .conditional } else { base }
		result.complete = result.complete && !flags.has(.conditional)
		result.definitions << Definition{ ...definition, modifiers: flags }
	}
}

fn Context.for_item(item Item, parents []Context) Context {
	owner := item.parent
	parent := if owner < 0 { Context{} } else { parents[owner] }
	mut flags := parent.modifiers | item.modifiers
	if item.kind in conditional_containers {
		flags.set(.conditional)
	}
	return Context{parent.module, flags}
}

fn (s &Scope) select(name string, external bool,
	use MemberUse) MemberSelection {
	if !s.complete {
		return MemberSelection{ rank: .primary }
	}
	mut found := ?&Definition(none)
	mut best := MemberRank.absent
	mut cursor := s.heads[name]
	for cursor > 0 {
		index := cursor - 1
		cursor = s.links[index]
		definition := &s.definitions[index]
		rank := use.rank(definition.kind)
		if rank == .absent || int(rank) < int(best) {
			continue
		}
		visible := !external || definition.modifiers.has(.exported)
		unconditional := !definition.modifiers.has(.conditional)
		unique := rank != best && visible && unconditional
		found = if unique { ?&Definition(definition) } else { none }
		best = rank
	}
	return MemberSelection{found, best}
}

fn (s MemberSelection) merge(other MemberSelection) MemberSelection {
	if s.rank != other.rank {
		return if int(s.rank) > int(other.rank) { s } else { other }
	}
	left := s.definition or { return s }
	right := other.definition or { return other }
	definition := if left.id == right.id { s.definition } else { none }
	return MemberSelection{definition, s.rank}
}
