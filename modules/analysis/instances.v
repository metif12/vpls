module analysis

import modules.hir { Body, Item, ItemId, SymbolId }
import modules.resolve { ReferenceCursor, Substitution, MemberSite }

type InstanceCache = map[&Item]&TemplateBindings

struct TemplateBindings {
mut:
	external bool
	types    []&Substitution
	members  map[int]MemberBinding
}

struct TemplateNode {
	Declaration
	bindings &TemplateBindings
mut:
	calls []InstanceCall
}

struct InstanceCall {
	site   ReferenceCursor
	callee int
}

struct Expansion {
	node   int
	args   ?&Substitution
	size   int
	parent int = -1
	via    int = -1
}

struct InstanceGraph {
	project &Project
mut:
	nodes []TemplateNode
	slots map[&Item]int
	work  []Expansion
}

fn (mut g InstanceGraph) register(decl Declaration) int {
	item := decl.item
	if slot := g.slots[item] { return slot }
	slot := g.nodes.len
	g.slots[item] = slot
	exported := item.modifiers.has(.exported)
	binding := g.project.instances[item] or {
		&TemplateBindings{ external: exported }
	}
	g.nodes << TemplateNode{decl, binding, []}
	if binding.external {
		g.work << Expansion{ node: slot }
	}
	for args in binding.types {
		g.work << Expansion{ node: slot, args: args }
	}
	return slot
}

fn (g &InstanceGraph) growing(next Expansion) bool {
	if next.parent < 0 { return false }
	caller := g.work[next.parent].node
	mut prior := next.parent
	for prior >= 0 {
		step := g.work[prior]
		prior = step.parent
		if prior < 0 || step.node != next.node { continue }
		if step.via != next.via || step.size >= next.size { continue }
		if g.work[prior].node == caller { return true }
	}
	return false
}

fn (mut g InstanceGraph) follow(edge InstanceCall, parent int,
	outer ?&Substitution) {
	node := g.nodes[edge.callee]
	mut binding := node.bindings
	if parent >= 0 && outer == none {
		if binding.external { return }
		binding.external = true
		g.work << Expansion{ node: edge.callee }
		return
	}
	call := edge.site.called(g.project.world, instance: outer) or { return }
	if call.owner != node.symbol.owner { return }
	types := call.arguments or { return }
	if binding.types.any(it.same(types)) { return }
	size := types.extent() or { return }
	via := edge.site.id.index
	step := Expansion{edge.callee, types, size, parent, via}
	if g.growing(step) { return }
	binding.types << types
	g.work << step
}

fn (mut g InstanceGraph) calls(body &Body, target int, name string) {
	p := g.project
	caller := p.declared(body.owner.symbol()) or { return }
	owner := g.nodes[target].symbol.owner
	for ref in body.reference_sites.ordered {
		site := ReferenceCursor.call(body, ref.id, name) or { continue }
		edge := InstanceCall{site, target}
		if !caller.item.is_template() {
			g.follow(edge, -1, none)
			continue
		}
		call := site.called(p.world)
		if call != none && call.owner != owner { continue }
		slot := g.register(caller)
		g.nodes[slot].calls << edge
	}
}

fn (mut g InstanceGraph) region(query NamedRegions, region PreparedRegion) {
	target := g.slots[query.decl.item]
	for body in region.region.bodies { g.calls(body, target, query.name) }
}

fn (mut p Project) bindings(owner ItemId) ?&TemplateBindings {
	decl := p.declared(owner.symbol())?
	if found := p.instances[decl.item] { return found }
	mut g := InstanceGraph{ project: p }
	g.register(decl)
	for slot := 0; slot < g.nodes.len; slot++ {
		if p.world.control.checkpoint(0) { return none }
		node := g.nodes[slot]
		if node.item in p.instances { continue }
		node.regions(p).visit(mut g, none)
	}
	for i := 0; i < g.work.len; i++ {
		if p.world.control.checkpoint(0) { return none }
		step := g.work[i]
		for edge in g.nodes[step.node].calls {
			if p.world.control.checkpoint(0) { return none }
			g.follow(edge, i, step.args)
		}
	}
	if p.world.control.checkpoint(0) { return none }
	for node in g.nodes { p.instances[node.item] = node.bindings }
	return g.nodes[0].bindings
}

pub struct MemberBinding {
	external bool
pub:
	symbols []SymbolId
}

pub fn (p &Project) members(member MemberSite) MemberBinding {
	owner := member.body.owner
	mut binding := p.bindings(owner) or { return MemberBinding{} }
	at := member.selection.start
	if cached := binding.members[at] { return cached }
	mut hits := []SymbolId{}
	for i, args in binding.types {
		if p.world.control.checkpoint(i) { return MemberBinding{} }
		symbol := member.symbol(p.world, args) or { continue }
		if !hits.any(it == symbol) { hits << symbol }
	}
	result := MemberBinding{binding.external, hits}
	if !p.world.control.checkpoint(0) { binding.members[at] = result }
	return result
}
