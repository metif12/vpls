module resolve

import modules.hir { DefId, TypeId, TypeRefs }

pub enum TypeStatus as u8 {
	missing
	bound
	ambiguous
	not_type
	incomplete
	foreign
	comptime
	dependent
	invalid
}

enum TypeLookup as u8 {
	complete
	incomplete
	foreign
	comptime
	dependent
	invalid
}

@[noinit]
pub struct TypeResolution {
	state TypeLookup
pub:
	candidates Entries[Definition]
}

pub struct TypeBinding[T] {
pub:
	reference hir.TypeId
	target    T
}

@[noinit]
pub struct TypeBindings {
	world &World
pub:
	context    TypeContext
	references TypeRefs
	builtins   Entries[TypeBinding[Builtin]]
	parameters Entries[TypeBinding[ParameterId]]
	names      Entries[TypeBinding[TypeResolution]]
	deferred   Entries[TypeId]
}

struct TypeBinder {
	world      &World
	context    TypeContext
	references TypeRefs
mut:
	builtins   []TypeBinding[Builtin]
	parameters []TypeBinding[ParameterId]
	names      []TypeBinding[TypeResolution]
	deferred   []TypeId
}

pub fn (r TypeResolution) status() TypeStatus {
	match r.state {
		.complete {}
		.incomplete { return .incomplete }
		.foreign { return .foreign }
		.comptime { return .comptime }
		.dependent { return .dependent }
		.invalid { return .invalid }
	}
	count := r.candidates.len()
	return match true {
		count == 0 { .missing }
		count > 1 { .ambiguous }
		r.candidates[0].is_type() { .bound }
		else { .not_type }
	}
}

pub fn (r TypeResolution) definition() ?DefId {
	if r.status() != .bound {
		return none
	}
	return r.candidates[0].id
}

fn TypeResolution.from(found Resolution) TypeResolution {
	state := if found.complete { TypeLookup.complete } else { .incomplete }
	return TypeResolution{state, Entries.from(found.definitions)}
}

fn (d Definition) is_type() bool {
	return d.kind in [
		.structure,
		.union_type,
		.enumeration,
		.interface_type,
		.type_alias,
	]
}

fn TypeBinding.find[T](bindings []TypeBinding[T], reference TypeId) ?T {
	mut start := 0
	mut end := bindings.len
	for start < end {
		middle := start + (end - start) / 2
		binding := bindings[middle]
		match true {
			binding.reference == reference { return binding.target }
			binding.reference < reference { start = middle + 1 }
			else { end = middle }
		}
	}
	return none
}
