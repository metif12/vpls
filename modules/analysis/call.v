module analysis

import modules.ast { Call, Function, Invocation }
import modules.hir { Inlay, Item, Span }
import modules.task { Control }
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
		label := Span{name.start - base, name.end - base}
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
	if d.item.kind !in [.function_declaration, .interface_method] { return none }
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
