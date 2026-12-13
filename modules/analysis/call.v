module analysis

import modules.ast { Argument, Call, Invocation }
import modules.hir { Occurrence, Origin, ParameterSite, Span, SymbolId }
import modules.task { Control }
import modules.sequence { sort_unique }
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

pub struct CallGroup {
pub:
	function Declaration
	document &text.Snapshot @[required]
pub mut:
	sites []Span
}

pub enum CallDirection {
	incoming
	outgoing
}

pub struct CallHierarchy {
pub:
	root      Declaration   @[required]
	direction CallDirection @[required]
mut:
	slots  map[FileId]map[int]int
	groups []CallGroup
}

fn (mut h CallHierarchy) record(project &Project, id SymbolId, site Span) {
	if id.kind != .declaration { return }
	owner := id.owner
	if slot := h.slots[owner.file][owner.ordinal] {
		h.groups[slot].sites << site
		return
	}
	target := project.declared(id) or { return }
	if !target.item.is_function() { return }
	caller := if h.direction == .incoming { target } else { h.root }
	h.slots[owner.file][owner.ordinal] = h.groups.len
	h.groups << CallGroup{target, caller.source.view.text, [site]}
}

pub fn (mut h CallHierarchy) collect(project &Project) ! {
	if h.direction == .outgoing { return h.callees(project) }
	found := project.declaration_references(h.root.symbol)
	project.world.control.poll(0)!
	for group in found.by_file() { h.callers(project, group)! }
}

fn (mut h CallHierarchy) callees(project &Project) ! {
	world := project.world
	root := h.root
	bound := root.source.bind(root.range, world)!
	known := bound.names.within(root.range)
	for i in 0 .. known.len() {
		world.control.poll(i)!
		site := known.at(i)
		if site.id.kind != .call { continue }
		h.record(project, site.id.symbol, site.selection)
	}
	for site in bound.dependent {
		if site.body.owner != root.symbol.owner { continue }
		use := site.body.reference(site.id)
		if use.occurrence(site.body) != .call { continue }
		point := site.selection
		targets := project.members(site).symbols
		for symbol in targets { h.record(project, symbol, point) }
	}
	world.control.poll(0)!
}

fn (mut h CallHierarchy) callers(project &Project, uses []Occurrence) ! {
	source := project.source(uses[0].file) or { return }
	index := source.index()
	for i, use in uses {
		project.world.control.poll(i)!
		if use.kind != .call { continue }
		owner := index.owner(use.range) or { continue }
		h.record(project, owner.item.symbol(), use.range)
	}
}

pub fn (mut h CallHierarchy) finish() []CallGroup {
	for mut group in h.groups { sort_unique(mut group.sites) }
	if h.direction == .outgoing {
		h.groups.sort(a.sites[0].start < b.sites[0].start)
	}
	return h.groups
}
