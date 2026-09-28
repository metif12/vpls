module resolve

import modules.hir { TypeId, TypeRefs }
import modules.vfs { FileId }

pub fn (w &World) bind_types(context TypeContext, refs TypeRefs) TypeBindings {
	mut bindings := TypeBindings{ context: context, references: refs }
	for id in refs.ids() {
		bindings.bind(w, id)
	}
	return bindings
}

fn (mut b TypeBindings) bind(world &World, id TypeId) {
	typ := b.references.get(id)
	named := match typ.kind {
		.named { true }
		.unknown, .expression, .inferred_length { false }
		.type_query, .structure, .union_shape { false }
		.lifetime { false }
		else { return }
	}
	if !named {
		b.deferred << id
		return
	}
	name := typ.text.trim_string_left('@')
	if parameter := b.context.slots[name] {
		b.parameters << TypeBinding[ParameterId]{id, parameter}
		return
	}
	if builtin := builtin_types[name] {
		b.builtins << TypeBinding[Builtin]{id, builtin}
		return
	}
	target := world.type_name(b.context, name)
	bound := TypeBinding[TypeResolution]{id, target}
	b.names << TypeBinding[TypeResolution]{ ...bound }
}

fn (w &World) type_name(context &TypeContext, name string) TypeResolution {
	if name.starts_with('$') {
		return TypeResolution{ status: .comptime }
	}
	dot := name.index_u8(`.`)
	if dot < 0 {
		return TypeResolution.from(w.type_unqualified(context.file, name))
	}
	alias := name[..dot]
	member := name[dot + 1..].trim_string_left('@')
	return match true {
		alias.len == 0, member.len == 0 {
			TypeResolution{ status: .invalid }
		}
		alias in ['C', 'JS'] {
			TypeResolution{ status: .foreign }
		}
		alias in context.slots, member.contains('.') {
			TypeResolution{ status: .dependent }
		}
		else {
			TypeResolution.from(w.qualified(context.file, alias, member))
		}
	}
}

fn (w &World) type_unqualified(file FileId, name string) Resolution {
	mut result := w.lookup(file, name)
	if !result.complete || result.definitions.len > 0 {
		return result
	}
	if 'builtin' !in w.paths {
		result.complete = false
		return result
	}
	builtin := w.paths['builtin']
	w.scopes[builtin].collect(name, true, false, mut result)
	return result
}
