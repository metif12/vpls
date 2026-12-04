module analysis

import modules.ast { Call, Function, Invocation }
import modules.hir { Inlay, Item, Span }
import modules.task { Control }
import modules.text
import modules.resolve { TypeLabels }
import modules.syntax { Element }
import modules.vfs { FileId, View }

@[noinit]
pub struct CallSite {
	view     View
	offset   int
	argument int
}

pub fn (s Source) call(offset int, control Control) ?CallSite {
	if control.checkpoint(0) {
		return none
	}
	prepared := s.region(Span{offset, offset}, control) or { return none }
	call := Call.at(prepared, offset)?
	name := call.name()?
	return CallSite{s.view, name.start, call.argument}
}

pub struct FormalParameter {
	Span
pub:
	name     string
	writable bool
}

fn (p FormalParameter) labels(argument Element) bool {
	if p.name in ['', '_'] { return false }
	if argument.kind != .name { return true }
	source := argument.tree.source
	word := source.substr_unsafe(argument.start, argument.trimmed_end())
	return word != p.name
}

pub type ParameterList = []FormalParameter

fn (mut slots ParameterList) add(group ast.Parameter, base int) {
	first := slots.len
	writable := group.syntax.after(.kw_mut) != none
	for name in ast.Children.new[ast.Name](group.syntax) {
		label := Span{name.start - base, name.last.end - base}
		slots << FormalParameter{label, name.borrowed_text(), writable}
	}
	if slots.len > first + 1 { return }
	node := group.syntax
	label := Span{node.start - base, node.trimmed_end() - base}
	if first == slots.len {
		slots << FormalParameter{label, '', writable}
		return
	}
	slots[first] = FormalParameter{label, slots[first].name, writable}
}

pub fn (d Declaration) parameters() ?ParameterList {
	if !d.item.is_function() { return none }
	tree := d.source.queries.syntax.tree
	node := d.origin.range.exact(tree, d.item.kind)?
	function := Function.cast(node)?
	mut slots := ParameterList{}
	for group in function.parameters() {
		slots.add(group, d.origin.signature.start)
	}
	return slots
}

@[noinit]
pub struct Signature {
	Description
pub:
	parameters ParameterList
	active     int
}

pub fn (mut p Project) signature(site CallSite) ?Signature {
	input := p.source(site.view.id)?
	if voidptr(input.view.text) != voidptr(site.view.text) {
		return none
	}
	link := p.definition(site.view.id, site.offset)?
	decl := p.declared(link.target.symbol)?
	parameters := decl.parameters()?
	description := decl.describe(.header)
	active := int_min(site.argument, parameters.len - 1)
	return Signature{description, parameters, active}
}

type ParameterCache = map[&Item]ParameterList

fn (mut cache ParameterCache) for_call(call Invocation, region &BoundRange) ?ParameterList {
	name := call.name()?
	link := region.source.definition_at(name.start)?
	decl := region.project.declared(link.target.symbol)?
	if slots := cache[decl.item] { return slots }
	slots := decl.parameters()?
	cache[decl.item] = slots
	return slots
}

struct InlayHints {
mut:
	parameters ParameterCache
	types      TypeLabels @[required]
	items      []Inlay
}

pub fn (p &Project) inlay_hints(file FileId, range Span) ![]Inlay {
	mut query := p.regions(file, range, .local_types)!
	labels := TypeLabels{ world: p.world, index: query.input.index() }
	mut hints := InlayHints{ types: labels }
	for {
		node := query.next() or { break }
		if node.kind == .token { continue }
		region := query.bind(node)!
		hints.region(region)!
	}
	p.world.control.check()!
	hints.items.sort(a.offset < b.offset)
	return hints.items
}

fn (mut h InlayHints) region(region &BoundRange) ! {
	control := region.project.world.control
	range := region.range
	h.types.collect(&region.source, range, mut h.items)!
	mut calls := SyntaxWindow{
		range:   range
		control: control
		kind:    .call_expression
		walk:    region.root.walk()
	}
	for node in calls {
		call := Invocation.cast(node) or { continue }
		params := h.parameters.for_call(call, region) or { continue }
		h.collect(call, params, range)
	}
	control.check()!
}

fn (mut h InlayHints) collect(call Invocation, params ParameterList, range Span) {
	for arg in ast.PositionalArguments.from(call.arguments) {
		child := arg.value
		if child.start >= range.end || arg.slot >= params.len { break }
		if child.start < range.start { continue }
		if child.kind in [.error, .missing] { continue }
		param := params[arg.slot]
		if !param.labels(child) { continue }
		h.items << Inlay{child.start, param.name, .parameter}
	}
}

@[noinit]
pub struct CallHierarchy {
	Declaration
	project &Project
}

pub fn (p &Project) call_hierarchy(symbol hir.SymbolId) ?CallHierarchy {
	decl := p.declared(symbol)?
	if !decl.item.is_function() { return none }
	return CallHierarchy{decl, p}
}

pub fn (h CallHierarchy) outgoing() ![]CallGroup {
	world := h.project.world
	bound := h.source.bind(h.range, world)!
	mut slots := map[&Item]int{}
	mut groups := []CallGroup{}
	sites := bound.names.within(h.range)
	for i in 0 .. sites.len() {
		if world.control.checkpoint(i) { return error('request cancelled') }
		site := sites.at(i)
		if site.id.kind != .call { continue }
		target := h.project.declared(site.id.symbol) or { continue }
		if !target.item.is_function() { continue }
		if slot := slots[target.item] {
			groups[slot].sites << site.selection
			continue
		}
		slots[target.item] = groups.len
		groups << CallGroup{target, h.source.view.text, [site.selection]}
	}
	return groups
}

pub fn (h CallHierarchy) incoming() ![]CallGroup {
	found := h.project.declaration_references(h.symbol)
	control := h.project.world.control
	control.check()!
	mut callers := []CallGroup{}
	for file in found.by_file() {
		source := h.project.source(file[0].file) or { continue }
		source.collect_callers(file, control, mut callers)!
	}
	return callers
}

pub struct CallGroup {
pub:
	function Declaration
	document &text.Snapshot @[required]
pub mut:
	sites []Span
}

fn (s Source) collect_callers(uses []hir.Occurrence, control Control,
	mut callers []CallGroup) ! {
	index := s.index()
	mut enclosing := Span{}
	for i, use in uses {
		if control.checkpoint(i) { return error('request cancelled') }
		if use.kind != .call { continue }
		if enclosing.contains(use.range) {
			callers.last().sites << use.range
			continue
		}
		owner := index.owner(use.range) or { continue }
		caller := s.declaration(owner.item.ordinal, 0) or { continue }
		if !caller.item.is_function() { continue }
		enclosing = caller.range
		callers << CallGroup{caller, s.view.text, [use.range]}
	}
}
