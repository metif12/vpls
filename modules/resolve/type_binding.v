module resolve

import modules.hir { TypeId, TypeRefs }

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

pub struct TypeResolution {
pub:
	status     TypeStatus
	candidates []Definition
}

pub struct TypeBinding[T] {
pub:
	reference hir.TypeId
	target    T
}

@[noinit]
pub struct TypeBindings {
pub:
	context    TypeContext
	references TypeRefs
pub mut:
	builtins   []TypeBinding[Builtin]
	parameters []TypeBinding[ParameterId]
	names      []TypeBinding[TypeResolution]
	deferred   []TypeId
}

fn TypeResolution.from(found Resolution) TypeResolution {
	count := found.definitions.len
	status := match true {
		!found.complete { TypeStatus.incomplete }
		count == 0 { .missing }
		count > 1 { .ambiguous }
		found.definitions[0].is_type() { .bound }
		else { .not_type }
	}
	return TypeResolution{status, found.definitions}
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
