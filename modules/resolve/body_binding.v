module resolve

import modules.hir {
	Body,
	NameSite,
	Reference,
	ReferenceId,
	Span,
	SymbolId,
	SymbolReference,
	ValueOrigin,
}

struct BodyBinder {
	world   &World
	body    &Body
	context ?TypeContext
mut:
	receivers []?MemberReceiver
}

fn (mut b BodyBinder) collect(mut out SourceBinder) {
	body := b.body
	for id in body.uses() {
		step := id.index
		if b.world.control.checkpoint(step) {
			return
		}
		use := body.references[step]
		matches := out.name == '' || use.name == out.name
		if !matches && use.input == 0 { continue }
		symbol := b.target(id) or { continue }
		if !matches { continue }
		selection := body.reference_sites.selection(id) or { continue }
		access := use.kind.occurrence()
		reference := symbol.occurrence(body, access) or { continue }
		out.sites << NameSite[SymbolReference]{reference, selection}
	}
}

fn (b &BodyBinder) value(origin ValueOrigin) ?MemberReceiver {
	slot := b.body.reference(origin.reference).input
	return b.receivers[slot - 1]
}

fn (mut b BodyBinder) target(id ReferenceId) ?SymbolId {
	reference := b.body.reference(id)
	receiver := reference.operand(b.body) or {
		return b.unqualified(id, reference)
	}
	file := b.context?.index.file
	target := b.value(receiver) or {
		return b.imported(id, receiver, reference)
	}
	projected := b.project(target, receiver)?
	definition := b.world.member_definition(file, projected, reference)?
	return b.definition(id, definition)
}

fn (mut b BodyBinder) unqualified(id ReferenceId,
	reference Reference) ?SymbolId {
	body := b.body
	first := body.visible(id, reference.name) or {
		return b.module_target(id, reference)
	}
	local := body.binding(id, first)?
	original := body.original(local)?
	target := b.local_symbol(original)?
	visible := if original == local { target } else { local.symbol(body.owner) }
	if reference.input == 0 {
		return visible
	}
	origin := body.types.get(original) or { return visible }
	projected := b.local_value(origin) or { return visible }
	b.receivers[reference.input - 1] = projected
	return visible
}

fn (b &BodyBinder) local_symbol(original hir.LocalId) ?SymbolId {
	body := b.body
	symbol := original.symbol(body.owner)
	local := body.local(original)
	if local.kind == .implicit { return none }
	if local.kind == .pattern {
		origin := body.types.get(original)?
		receiver := b.value(origin)?
		if receiver.typ.nominal.kind != .variant { return none }
	}
	if local.kind != .type_parameter || local.scope != hir.root_scope {
		return symbol
	}
	context := b.context or { return symbol }
	return context.parameter(local.name) or { symbol }
}

fn (b &BodyBinder) project(receiver MemberReceiver,
	origin hir.ValueOrigin) ?MemberReceiver {
	mut projected := receiver
	for use in b.body.projections(origin) {
		projected = b.world.project(projected, use)?
	}
	return projected
}

fn (b &BodyBinder) local_value(origin ValueOrigin) ?MemberReceiver {
	projected := b.project(b.value(origin)?, origin)?
	return match projected.kind {
		.instance, .callable { projected }
		.type_name { none }
	}
}

fn (b &BodyBinder) locals(mut out SourceBinder) {
	body := b.body
	for id in body.declarations() {
		selection := body.local_sites.selection(id) or { continue }
		symbol := b.local_symbol(id) or { continue }
		reference := symbol.occurrence(body, .declaration) or { continue }
		out.sites << NameSite[SymbolReference]{reference, selection}
	}
}

fn (mut b BodyBinder) imported(id ReferenceId, receiver hir.ValueOrigin,
	reference Reference) ?SymbolId {
	body := b.body
	root := body.reference(receiver.reference)
	if !receiver.plain() || root.operand(body) != none {
		return none
	}
	if reference.kind in [.field, .layout_field] {
		return none
	}
	if body.visible(receiver.reference, root.name) != none {
		return none
	}
	context := b.context?
	if context.parameter(root.name) != none || root.name in ['C', 'JS', '_'] {
		return none
	}
	shadowed := b.world.lookup(context.index.file, root.name)
	if shadowed != missing_name {
		return none
	}
	found := b.world.qualified(context.index.file, root.name, reference.name)
	return b.declaration(id, found, reference.kind)
}

fn (mut b BodyBinder) module_target(id ReferenceId,
	reference Reference) ?SymbolId {
	if reference.kind == .capture {
		return none
	}
	context := b.context?
	name := reference.name
	if symbol := context.parameter(name) {
		return symbol
	}
	if name == '_' {
		return none
	}
	is_type := reference.kind in [.type_name, .signature_type]
	if is_type && hir.is_builtin_type(name) {
		return none
	}
	found := b.world.unqualified(context.index.file, name)
	return b.declaration(id, found, reference.kind)
}

fn (mut b BodyBinder) declaration(id ReferenceId, found Resolution,
	kind hir.ReferenceKind) ?SymbolId {
	if found !is Definition { return none }
	definition := found as Definition
	if kind in [.type_name, .signature_type] && !definition.is_type() {
		return none
	}
	return b.definition(id, definition)
}

fn (mut b BodyBinder) definition(id ReferenceId,
	definition Definition) ?SymbolId {
	owner := definition.id.owner
	target := definition.id
	slot := b.body.reference(id).input - 1
	if slot < 0 {
		return target
	}
	if definition.kind == .variant {
		b.receivers[slot] = b.world.variant_value(owner)
		return target
	}
	if nominal := Nominal.from(definition) {
		shape := b.body.annotation(id)
		typ := ValueType{nominal, shape}
		b.receivers[slot] = MemberReceiver{typ, .type_name}
		return target
	}
	typ := b.world.value_type(owner) or { return target }
	kind := if definition.kind in [.function, .method] {
		ReceiverKind.callable
	} else {
		ReceiverKind.instance
	}
	b.receivers[slot] = MemberReceiver{typ, kind}
	return target
}
