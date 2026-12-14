module analysis

import modules.hir { Body, Item, SymbolId }
import modules.resolve { ReferenceCursor, Substitution }

type InstanceCache = map[&Item]&TemplateBindings

pub struct MemberBinding {
	external bool
pub:
	symbols []SymbolId
}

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
	node int
	args ?&Substitution
	path ?ExpansionPath
}

struct ExpansionPath {
	parent int
	via    int
	size   int
}

struct InstanceGraph {
	project &Project
mut:
	nodes []TemplateNode
	slots map[&Item]int
	work  []Expansion
}

fn InstanceGraph.bindings(project &Project,
	decl Declaration) ?&TemplateBindings {
	if found := project.instances[decl.item] { return found }
	mut g := InstanceGraph{ project: project }
	g.register(decl)
	for slot := 0; slot < g.nodes.len; slot++ {
		if project.world.control.checkpoint(0) { return none }
		node := g.nodes[slot]
		if node.item in project.instances { continue }
		query := NamedRegions.of(project, node.Declaration)
		query.visit(mut g, none)
	}
	for i := 0; i < g.work.len; i++ {
		if project.world.control.checkpoint(0) { return none }
		g.expand(i)?
	}
	if project.world.control.checkpoint(0) { return none }
	mut cache := g.project
	for node in g.nodes { cache.instances[node.item] = node.bindings }
	return g.nodes[0].bindings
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

fn (g &InstanceGraph) growing(node int, path ExpansionPath) bool {
	caller := g.work[path.parent].node
	mut prior := path.parent
	for {
		step := g.work[prior]
		edge := step.path or { return false }
		prior = edge.parent
		if step.node != node || edge.via != path.via { continue }
		if edge.size >= path.size { continue }
		if g.work[prior].node == caller { return true }
	}
	return false
}

fn (mut g InstanceGraph) follow(edge InstanceCall, parent ?int) {
	node := g.nodes[edge.callee]
	mut binding := node.bindings
	mut outer := ?&Substitution(none)
	if index := parent { outer = g.work[index].args }
	if parent != none && outer == none {
		if binding.external { return }
		binding.external = true
		g.work << Expansion{ node: edge.callee }
		return
	}
	call := edge.site.callable(g.project.world, outer) or { return }
	if call.owner != node.symbol.owner { return }
	types := call.arguments or { return }
	if binding.types.any(it.compare(types) == .compatible) { return }
	size := types.extent() or { return }
	mut path := ?ExpansionPath(none)
	if index := parent {
		next := ExpansionPath{index, edge.site.id.index, size}
		if g.growing(edge.callee, next) { return }
		path = next
	}
	binding.types << types
	g.work << Expansion{edge.callee, types, path}
}

fn (mut g InstanceGraph) calls(body &Body, target int, name string) {
	p := g.project
	caller := p.declared(body.owner.symbol()) or { return }
	owner := g.nodes[target].symbol.owner
	template := caller.item.is_template()
	for ref in body.reference_sites.ordered {
		site := ReferenceCursor.call(body, ref.id, name) or { continue }
		edge := InstanceCall{site, target}
		if !template {
			g.follow(edge, none)
			continue
		}
		call := site.callable(p.world, none)
		if call != none && call.owner != owner { continue }
		slot := g.register(caller)
		g.nodes[slot].calls << edge
	}
}

fn (mut g InstanceGraph) region(query &NamedRegions, area PreparedRegion) {
	target := g.slots[query.decl.item]
	for body in area.region.bodies { g.calls(body, target, query.name) }
}

fn (mut g InstanceGraph) expand(index int) ? {
	step := g.work[index]
	for edge in g.nodes[step.node].calls {
		if g.project.world.control.checkpoint(0) { return none }
		g.follow(edge, index)
	}
}
