module analysis

import modules.ast { Argument, Call, Invocation }
import modules.hir { Occurrence, Origin, ParameterSite, Span, SymbolId }
import modules.task { Control }
import modules.text
import modules.resolve { BindingSites, InferredType, TypeLabels }
import modules.vfs { FileId, View }

@[noinit]
pub struct CallSite {
	view     View
	offset   int
	argument int
}

pub fn (s Source) call(offset int, control Control) ?CallSite {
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
	active     ?u32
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
	mut active := ?u32(none)
	if parameters.len > 0 {
		active = u32(int_min(site.argument, parameters.len - 1))
	}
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
	labels := p.world.type_labels(file) or { return error('missing source') }
	mut hints := InlayHints{ types: labels }
	for {
		node := query.next() or { break }
		if node.kind == .token { continue }
		region := query.bind(node)!
		hints.region(region)!
	}
	p.world.control.poll(0)!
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
	control.poll(0)!
}

fn (mut h InlayHints) arguments(call Invocation, region &BoundRange) {
	name := call.name() or { return }
	site := region.source.names.symbol_at(name.start) or { return }
	decl := region.project.declared(site.id) or { return }
	count := decl.origin.formals.len
	if count == 0 { return }
	range := region.range
	for arg in call.inputs() {
		child := arg.value
		if child.start >= range.end || arg.slot >= count { break }
		if child.start < range.start { continue }
		if child.kind in [.field_initializer, .token] { continue }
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

struct Callees {
	CallHierarchy
	known BindingSites
mut:
	next   int
	slots  map[FileId]map[int]int
	groups []CallGroup
}

fn (mut c Callees) record(symbol SymbolId, site Span) {
	if symbol.kind != .declaration { return }
	owner := symbol.owner
	if slot := c.slots[owner.file][owner.ordinal] {
		c.groups[slot].sites << site
		return
	}
	target := c.project.declared(symbol) or { return }
	if !target.item.is_function() { return }
	c.slots[owner.file][owner.ordinal] = c.groups.len
	c.groups << CallGroup{target, c.source.view.text, [site]}
}

fn (mut c Callees) before(end int) ! {
	control := c.project.world.control
	for c.next < c.known.len() {
		control.poll(c.next)!
		site := c.known.at(c.next)
		if site.selection.start >= end { return }
		c.next++
		if site.id.kind != .call { continue }
		c.record(site.id.symbol, site.selection)
	}
}

pub fn (h CallHierarchy) outgoing() ![]CallGroup {
	world := h.project.world
	bound := h.source.bind(h.range, world)!
	known := bound.names.within(h.range)
	mut calls := Callees{ CallHierarchy: h, known: known }
	for site in bound.dependent {
		if site.body.owner != h.symbol.owner { continue }
		use := site.body.reference(site.id)
		if use.occurrence(site.body) != .call { continue }
		calls.before(site.selection.start)!
		for symbol in h.project.members(site).symbols {
			calls.record(symbol, site.selection)
		}
	}
	calls.before(h.range.end)!
	world.control.poll(0)!
	return calls.groups
}

pub fn (h CallHierarchy) incoming() ![]CallGroup {
	found := h.project.declaration_references(h.symbol)
	h.project.world.control.poll(0)!
	mut callers := []CallGroup{}
	for group in found.by_file() { h.collect(group, mut callers)! }
	return callers
}

pub struct CallGroup {
pub:
	function Declaration
	document &text.Snapshot @[required]
pub mut:
	sites []Span
}

fn (h CallHierarchy) collect(uses []Occurrence, mut callers []CallGroup) ! {
	source := h.project.source(uses[0].file) or { return }
	control := h.project.world.control
	index := source.index()
	mut enclosing := Span{}
	for i, use in uses {
		control.poll(i)!
		if use.kind != .call { continue }
		if enclosing.contains(use.range) {
			callers.last().sites << use.range
			continue
		}
		owner := index.owner(use.range) or { continue }
		caller := source.declaration(owner.item.ordinal, 0) or { continue }
		if !caller.item.is_function() { continue }
		enclosing = caller.range
		callers << CallGroup{caller, source.view.text, [use.range]}
	}
}
