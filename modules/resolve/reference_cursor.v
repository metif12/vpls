module resolve

import modules.ast { FieldArgument }
import modules.hir { ArgumentSource, Body, ReferenceId }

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

fn (s ReferenceCursor) binder(w &World, call CallEvidence) ?BodyBinder {
	file := w.scope(s.body.owner.file)?
	query := &ReceiverQuery{ focus: s.id, call: call }
	context := TypeContext.from(file.index, s.body.owner)
	return BodyBinder{file, s.body, context, query}
}

fn (site ReferenceCursor) parameters(w &World, edit FieldArgument) ?Parameters {
	ref := site.body.reference(site.id)
	if ref.kind != .callee { return none }
	formula := site.body.actuals.get(site.id)?
	call := CallEvidence{site.body.arguments(formula.range), edit}
	binder := site.binder(w, call)?
	callable := binder.value(site.id)?
	if callable !is Callable { return none }
	return callable.parameters(w)
}

fn (s ReferenceCursor) parameter(entry hir.LocalEntry, name hir.TypeName,
	context TypeContext) ?ValueType {
	if name.qualifier != '' { return none }
	id := s.body.names_at(s.id).binding(entry)?
	local := s.body.local(id)
	if local.kind != .type_parameter { return none }
	if local.scope != hir.root_scope { return none }
	symbol := context.parameter(name.name)?
	return ValueType{ head: symbol, shape: name.shape }
}

struct CallEvidence {
	sources []ArgumentSource
	edit    ?FieldArgument
}

fn (e CallEvidence) at(slot int) ?ArgumentSource {
	mut at := slot
	if edit := e.edit {
		if slot == edit.record { return none }
		value := edit.positional or { edit.record }
		if value != edit.record && slot >= value { at++ }
	}
	return e.sources[at] or { none }
}

struct ReceiverQuery {
	focus ReferenceId
	call  CallEvidence
mut:
	output  ReceiverSlot
	values  map[int]?MemberReceiver
	pending []ReferenceId
	active  ?ReferenceId
}

fn (mut q ReceiverQuery) read(id ReferenceId, b &BodyBinder) ?MemberReceiver {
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
		if b.world.control.checkpoint(step) { return none }
		last := q.pending.last()
		if last.index in q.values {
			q.pending.delete_last()
			continue
		}
		q.active = last
		depth := q.pending.len
		q.output.value = none
		b.target(last) or {}
		if q.pending.len != depth { continue }
		q.values[last.index] = q.output.value
		q.pending.delete_last()
	}
	return q.values[id.index]
}
