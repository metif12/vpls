module analysis

import modules.ast { Argument, Call, Invocation }
import modules.hir { Item, Origin, ParameterSite, Span, SymbolId }
import modules.task { Control }
import modules.text
import modules.resolve { InferredType, TypeLabels }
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

@[noinit]
pub struct Signature {
	Description
pub:
	parameters []ParameterSite
	active     int
}

pub fn (mut p Project) signature(site CallSite) ?Signature {
	input := p.source(site.view.id)?
	if voidptr(input.view.text) != voidptr(site.view.text) {
		return none
	}
	link := p.definition(site.view.id, site.offset)?
	decl := p.declared(link.target.symbol)?
	if !decl.item.is_function() { return none }
	parameters := decl.origin.formals
	description := decl.describe(.header)
	active := int_min(site.argument, parameters.len - 1)
	return Signature{description, parameters, active}
}

pub struct ParameterHint {
pub:
	offset   int
	label    string
	function SymbolId @[required]
	slot     int
}

fn (d Declaration) argument_hint(arg Argument) ?ParameterHint {
	site := d.origin.formals[arg.slot]
	signature := d.origin.signature.text(d.source.view.text.content)
	name := site.name.text(signature)
	if name in ['', '_'] { return none }
	mut value := arg.value
	for value.kind in [.argument, .group_expression] {
		value = value.children().only_node()?
	}
	if value.kind in [.error, .missing] { return none }
	if value.kind == .name {
		mut words := value.children()
		if words.token()?.matches(name) { return none }
	}
	return ParameterHint{arg.value.start, name, d.symbol, arg.slot}
}

pub type Inlay = ParameterHint | resolve.InferredType

pub fn (hint Inlay) symbol() ?SymbolId {
	return match hint {
		InferredType { hint.typ }
		ParameterHint { hint.function }
	}
}

pub fn (hint Inlay) selection(origin &Origin) ?Span {
	if hint is ParameterHint {
		site := origin.formals[hint.slot] or { return none }
		start := origin.signature.start + site.name.start
		return Span{start, start + hint.label.len}
	}
	symbol := (hint as resolve.InferredType).typ?
	return origin.selection(symbol.kind, symbol.slot)
}

struct InlayHints {
mut:
	types TypeLabels @[required]
	items []Inlay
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
		h.arguments(call, region)
	}
	control.check()!
}

fn (mut h InlayHints) arguments(call Invocation, region &BoundRange) {
	name := call.name() or { return }
	site := region.source.names.symbol_at(name.start) or { return }
	decl := region.project.declared(site.id) or { return }
	count := decl.origin.formals.len
	if count == 0 { return }
	range := region.range
	for arg in ast.PositionalArguments.from(call.arguments) {
		child := arg.value
		if child.start >= range.end || arg.slot >= count { break }
		if child.start < range.start { continue }
		hint := decl.argument_hint(arg) or { continue }
		h.items << hint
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
