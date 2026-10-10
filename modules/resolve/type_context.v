module resolve

import modules.lexer { Identifier }
import modules.vfs { FileId }
import modules.hir { Index, Item, ItemId, Origin, Span, SymbolId }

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
	range  Span
	symbol SymbolId
}

pub fn TypeContext.new(file FileId, parameters []string) !TypeContext {
	mut context := TypeContext{ file: file }
	for spelling in parameters {
		parameter := TypeParameter{ name: Identifier.unescape(spelling) }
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
		context.inherit(index, current, item, origin)!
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

fn (mut c TypeContext) inherit(index &Index, owner ItemId,
	item &Item, origin &Origin) ! {
	parameters := match item.parameters {
		hir.ParameterList { item.parameters }
		hir.ParameterError { return error('incomplete generic parameter list') }
	}
	if parameters.len() == 0 {
		return
	}
	mut declared := map[string]bool{}
	for slot in 0 .. parameters.len() {
		spelling := parameters.get(slot)
		name := Identifier.unescape(spelling)
		if name in declared {
			return error('duplicate generic parameter: ${name}')
		}
		declared[name] = true
		if name in c.slots {
			continue
		}
		symbol := index.parameter(owner, slot) or {
			return error('invalid generic parameter slot')
		}
		source := ParameterOrigin{origin.parameters[slot], symbol}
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
