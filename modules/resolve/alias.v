module resolve

import modules.hir { ValueUse }

enum AliasState as u8 {
	unseen
	active
	valid
	invalid
}

struct AliasGraph {
	edges ValueTypes
mut:
	states []AliasState
	path   []int
}

fn AliasGraph.new(world &World) AliasGraph {
	mut edges := []ValueFact{}
	for _, file in world.files {
		file.collect_aliases(mut edges)
	}
	edges.sort(a.owner < b.owner)
	return AliasGraph{
		edges:  ValueTypes{edges}
		states: []AliasState{len: edges.len}
	}
}

fn (f &FileScope) collect_aliases(mut edges []ValueFact) {
	for fact in f.types.facts {
		alias := fact.declared_alias(f.index) or { continue }
		edges << alias
	}
}

fn (mut g AliasGraph) resolved() ValueTypes {
	mut aliases := []ValueFact{cap: g.edges.facts.len}
	for slot in 0 .. g.edges.facts.len {
		fact := g.resolve(slot) or { continue }
		aliases << fact
	}
	return ValueTypes{aliases}
}

fn (mut g AliasGraph) resolve(slot int) ?ValueFact {
	mut current := slot
	g.path.clear()
	for {
		current = g.visit(current) or { break }
	}
	valid := g.states[current] == .valid
	state := if valid { AliasState.valid } else { AliasState.invalid }
	for item in g.path {
		g.states[item] = state
	}
	return if valid { g.edges.facts[slot] } else { none }
}

fn (mut g AliasGraph) visit(slot int) ?int {
	if g.states[slot] != .unseen {
		return none
	}
	g.states[slot] = .active
	g.path << slot
	owner := g.edges.facts[slot].typ.nominal.alias_owner() or {
		g.states[slot] = .valid
		return none
	}
	return g.edges.find(owner)
}

fn (w &World) representation(value ValueType) ?ValueType {
	mut typ := value
	for typ.shape.head() == .nominal {
		owner := typ.nominal.alias_owner() or { break }
		typ = w.aliases.get(owner)?
	}
	return typ
}

fn (w &World) construct(value ValueType) ?MemberReceiver {
	base := w.representation(value)?
	allowed := match base.shape.head() {
		.nominal { base.nominal.kind == .aggregate }
		else { true }
	}
	return if allowed { MemberReceiver{value, .instance} } else { none }
}

fn (w &World) project(receiver MemberReceiver,
	use ValueUse) ?MemberReceiver {
	kind := match use {
		.construct, .typed { ReceiverKind.type_name }
		.call { ReceiverKind.callable }
		.application, .specialize { receiver.kind }
		else { ReceiverKind.instance }
	}
	if receiver.kind != kind {
		return none
	}
	if use == .specialize {
		return if kind == .instance { none } else { receiver }
	}
	if use == .application && kind != .instance {
		return receiver
	}
	if use == .construct {
		return w.construct(receiver.typ)
	}
	if use in [.typed, .call] {
		return MemberReceiver{receiver.typ, .instance}
	}
	projected := w.project_type(receiver.typ, use)?
	return MemberReceiver{projected, .instance}
}

fn (w &World) project_type(value ValueType, use ValueUse) ?ValueType {
	if value.nominal.kind != .alias || use == .address {
		return value.project(use)
	}
	typ := w.representation(value)?
	indexing := use in [.index, .application, .checked_index]
	if !indexing || typ.shape.head() != .reference {
		return typ.project(use)
	}
	pointee := typ.project(.dereference)?
	target := w.representation(pointee)?
	return match target.shape.head() {
		.array, .fixed_array, .map { target.project(use) }
		else { pointee }
	}
}
