module resolve

import modules.hir { TypeId, TypeRefs }
import modules.vfs { FileId }

pub fn (w &World) bind_types(context TypeContext, refs TypeRefs) TypeBindings {
	mut binder := TypeBinder{ world: w, context: context, references: refs }
	for id in refs.ids() {
		binder.bind(id)
	}
	return TypeBindings{
		world:      w
		context:    context
		references: refs
		builtins:   Entries.from(binder.builtins)
		parameters: Entries.from(binder.parameters)
		names:      Entries.from(binder.names)
		deferred:   Entries.from(binder.deferred)
	}
}

fn (mut b TypeBinder) bind(id TypeId) {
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
	target := b.world.type_name(b.context, name)
	bound := TypeBinding[TypeResolution]{id, target}
	b.names << TypeBinding[TypeResolution]{ ...bound }
}

fn (w &World) type_name(context &TypeContext, name string) TypeResolution {
	if name.starts_with('$') {
		return TypeResolution{ state: .comptime }
	}
	dot := name.index_u8(`.`)
	if dot < 0 {
		return TypeResolution.from(w.unqualified(context.file, name))
	}
	alias := name[..dot]
	member := name[dot + 1..].trim_string_left('@')
	return match true {
		alias.len == 0, member.len == 0 {
			TypeResolution{ state: .invalid }
		}
		alias in ['C', 'JS'] {
			TypeResolution{ state: .foreign }
		}
		alias in context.slots, member.contains('.') {
			TypeResolution{ state: .dependent }
		}
		else {
			TypeResolution.from(w.qualified(context.file, alias, member))
		}
	}
}

fn (w &World) unqualified(file FileId, name string) Resolution {
	mut result := w.lookup(file, name)
	if !result.complete || result.definitions.len > 0 {
		return result
	}
	scope := w.files[file] or { return result }
	builtin := w.imports[scope.module]['builtin'] or {
		result.complete = false
		return result
	}
	w.scopes[builtin].collect(name, true, false, mut result)
	return result
}
