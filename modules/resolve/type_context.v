module resolve

import modules.vfs { FileId }
import modules.hir { Index, Item, ItemId, Origin, ParameterList, Span }

@[noinit]
pub struct ParameterId {
	index int
}

@[noinit]
pub struct TypeContext {
pub:
	file FileId
mut:
	parameters []TypeParameter
	slots      map[string]ParameterId
}

@[noinit]
pub struct TypeParameter {
pub:
	name   string
	origin ?ParameterOrigin
}

pub struct ParameterOrigin {
pub:
	owner ItemId
	range Span
}

pub fn TypeContext.new(file FileId, parameters []string) !TypeContext {
	mut context := TypeContext{ file: file }
	for spelling in parameters {
		parameter := TypeParameter{ name: spelling.trim_string_left('@') }
		context.declare(parameter)!
	}
	return context
}

pub fn (c &TypeContext) parameter(id ParameterId) TypeParameter {
	return c.parameters[id.index]
}

pub fn TypeContext.from(index &Index, owner ItemId) !TypeContext {
	mut item := index.item(owner) or {
		return error('unknown type context owner')
	}
	mut origin := index.origin(owner) or {
		return error('unknown type context owner')
	}
	mut current := owner
	mut context := TypeContext{ file: index.file }
	for {
		context.inherit(current, item, origin)!
		parent := item.parent
		if parent < 0 {
			break
		}
		current = index.ids[parent]
		item = index.surface.items[parent]
		origin = index.surface.origins[parent]
	}
	return context
}

fn (mut c TypeContext) inherit(owner ItemId, item &Item, origin &Origin) ! {
	parameters := match item.parameters {
		ParameterList { item.parameters }
		hir.ParameterError { return error('incomplete generic parameter list') }
	}
	if parameters.len() == 0 {
		return
	}
	mut declared := map[string]bool{}
	for slot in 0 .. parameters.len() {
		spelling := parameters.get(slot)
		name := spelling.trim_string_left('@')
		if name in declared {
			return error('duplicate generic parameter: ${name}')
		}
		declared[name] = true
		if name in c.slots {
			continue
		}
		source := ParameterOrigin{owner, origin.parameters[slot]}
		parameter := TypeParameter{name, source}
		c.declare(parameter)!
	}
}

fn (mut c TypeContext) declare(parameter TypeParameter) ! {
	name := parameter.name
	valid := match true {
		name.len == 0, name == '_' { false }
		name.contains('.'), name.starts_with('$') { false }
		name in c.slots, name in builtin_types { false }
		else { true }
	}
	if !valid {
		return error('type parameters must be distinct non-builtin names')
	}
	c.slots[name] = ParameterId{c.parameters.len}
	c.parameters << TypeParameter{ ...parameter }
}
