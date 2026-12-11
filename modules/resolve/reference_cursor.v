module resolve

import modules.ast { FieldArgument }
import modules.hir { ValueInput, Body, ReferenceId, Span, SymbolId }

@[noinit]
pub struct ReferenceCursor {
pub:
	body &Body
	id   ReferenceId
}

pub fn ReferenceCursor.at(body &Body, offset int) ?ReferenceCursor {
	site := body.reference_sites.at(offset)?
	return ReferenceCursor{body, site.id}
}

pub fn ReferenceCursor.call(body &Body, id ReferenceId,
	name string) ?ReferenceCursor {
	ref := body.references[id.index] or { return none }
	if ref.kind != .callee || ref.identifier() != name { return none }
	return ReferenceCursor{body, id}
}

@[noinit]
pub struct MemberSite {
	ReferenceCursor
pub:
	selection Span
}

@[params]
pub struct CursorOptions {
pub:
	edit     ?FieldArgument
	instance ?&Substitution
}

fn (s ReferenceCursor) binder(world &World,
	options CursorOptions) ?BodyBinder {
	file := world.scope(s.body.owner.file)?
	query := &ReceiverQuery{ focus: s.id, edit: options.edit }
	context := TypeContext.from(file.index, s.body.owner)
	args := options.instance
	binder := BodyBinder{file, s.body, context, query, args, []}
	return binder.scoped()
}

pub fn (s ReferenceCursor) called(world &World,
	options CursorOptions) ?Callable {
	if s.body.reference(s.id).kind != .callee { return none }
	s.body.actuals.get(s.id)?
	binder := s.binder(world, options)?
	return binder.value(s.id)?.callable()
}

pub fn (s MemberSite) symbol(world &World, args &Substitution) ?SymbolId {
	binder := s.binder(world, instance: args)?
	return binder.symbol(s.id)
}

fn (s ReferenceCursor) parameter(entry hir.LocalEntry, name hir.TypeName,
	env TypeEnvironment) ?ValueType {
	if name.qualifier != '' { return none }
	id := s.body.names_at(s.id).binding(entry)?
	local := s.body.local(id)
	if local.kind != .type_parameter { return none }
	if local.scope != hir.root_scope { return none }
	symbol := env.context.parameter(name.name)?
	return ValueType.parameter(symbol, name.shape, env.substitution)
}

struct CallEvidence {
	sources []ValueInput
mut:
	edit ?FieldArgument
}

fn (e CallEvidence) at(slot int) ?ValueInput {
	mut at := slot
	if edit := e.edit {
		if slot == edit.record { return none }
		value := edit.positional or { edit.record }
		if value != edit.record && slot >= value { at++ }
	}
	return e.sources[at] or { none }
}

struct ReceiverQuery {
	focus ?ReferenceId
	edit  ?FieldArgument
mut:
	output  ReceiverSlot
	values  map[int]?MemberReceiver
	pending []ReferenceId
	active  ?ReferenceId
}

fn (mut q ReceiverQuery) read(id ReferenceId,
	binder &BodyBinder) ?MemberReceiver {
	if id.index in q.values { return q.values[id.index] }
	if parent := q.active {
		if id.index < parent.index { q.pending << id }
		return none
	}
	q.pending << id
	defer {
		q.active = none
		q.pending.clear()
	}
	for step := 0; q.pending.len > 0; step++ {
		if binder.world.control.checkpoint(step) { return none }
		last := q.pending.last()
		if last.index in q.values {
			q.pending.delete_last()
			continue
		}
		q.active = last
		depth := q.pending.len
		q.output.value = none
		binder.target(last) or {}
		if q.pending.len != depth { continue }
		q.values[last.index] = q.output.value
		q.pending.delete_last()
	}
	return q.values[id.index]
}
