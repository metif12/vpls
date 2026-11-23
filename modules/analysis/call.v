module analysis

import modules.ast { Call, Function, Invocation }
import modules.hir { Item, Span, SymbolId }
import modules.task { Control }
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
	name string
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
	for name in ast.Children.new[ast.Name](group.syntax) {
		label := Span{name.start - base, name.end - base}
		slots << FormalParameter{label, name.borrowed_text()}
	}
	if slots.len > first + 1 { return }
	node := group.syntax
	label := Span{node.start - base, node.trimmed_end() - base}
	if first == slots.len {
		slots << FormalParameter{label, ''}
		return
	}
	slots[first] = FormalParameter{label, slots[first].name}
}

fn (s Source) parameters(symbol SymbolId) ?ParameterList {
	if symbol.kind != .declaration { return none }
	index := s.index()
	item := index.item(symbol.owner)?
	if item.kind !in [.function_declaration, .interface_method] { return none }
	origin := index.origin(symbol.owner)?
	node := origin.range.exact(s.queries.syntax.tree, item.kind)?
	function := Function.cast(node)?
	mut slots := ParameterList{}
	for group in function.parameters() {
		slots.add(group, origin.signature.start)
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
	symbol := link.target.symbol
	source := p.source(symbol.owner.file) or { return none }
	parameters := source.parameters(symbol)?
	presentation := source.index().presentation(symbol)?
	description := Description{source.view.text, presentation}
	active := int_min(site.argument, parameters.len - 1)
	return Signature{description, parameters, active}
}

pub struct ParameterHint {
pub:
	offset int
	name   string
}

type ParameterCache = map[&Item]ParameterList

fn (mut cache ParameterCache) for_call(call Invocation, region &BoundRange) ?ParameterList {
	name := call.name()?
	link := region.source.definition_at(name.start)?
	symbol := link.target.symbol
	if symbol.kind != .declaration { return none }
	source := region.project.source(symbol.owner.file)?
	item := source.index().item(symbol.owner)?
	if slots := cache[item] { return slots }
	slots := source.parameters(symbol)?
	cache[item] = slots
	return slots
}

struct ArgumentHints {
mut:
	parameters ParameterCache
	items      []ParameterHint
}

pub fn (p &Project) parameter_hints(file FileId, range Span) ![]ParameterHint {
	mut hints := ArgumentHints{}
	mut query := p.regions(file, range)!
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

fn (mut h ArgumentHints) region(region &BoundRange) ! {
	control := region.project.world.control
	range := region.range
	mut walk := region.root.walk()
	for step := 0; ; step++ {
		if control.checkpoint(step) { return error('request cancelled') }
		node := walk.overlapping(range.start, range.end, control) or { break }
		call := Invocation.cast(node) or { continue }
		params := h.parameters.for_call(call, region) or { continue }
		h.collect(call, params, range)
	}
	control.check()!
}

fn (mut h ArgumentHints) collect(call Invocation, params ParameterList, range Span) {
	mut slot := 0
	for child in call.arguments {
		if child.start >= range.end || slot >= params.len { break }
		if child.kind == .field_initializer { break }
		slot += int(child.token == .comma)
		if child.kind == .token { continue }
		if child.start < range.start { continue }
		if child.kind in [.error, .missing] { continue }
		param := params[slot]
		if !param.labels(child) { continue }
		h.items << ParameterHint{child.start, param.name}
	}
}
