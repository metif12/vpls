module resolve

import modules.vfs { FileId }

@[noinit]
pub struct ParameterId {
	index int
}

@[noinit]
pub struct TypeContext {
	names []string
pub:
	file FileId
mut:
	slots map[string]ParameterId
}

pub fn TypeContext.new(file FileId, parameters []string) !TypeContext {
	mut context := TypeContext{
		names: parameters.map(it.trim_string_left('@'))
		file:  file
	}
	for index in 0 .. context.names.len {
		context.declare(index)!
	}
	return context
}

pub fn (c &TypeContext) parameter(id ParameterId) string {
	return c.names[id.index]
}

fn (mut c TypeContext) declare(index int) ! {
	name := c.names[index]
	valid := match true {
		name.len == 0, name == '_' { false }
		name.contains('.'), name.starts_with('$') { false }
		name in c.slots, name in builtin_types { false }
		else { true }
	}
	if !valid {
		return error('type parameters must be distinct non-builtin names')
	}
	c.slots[name] = ParameterId{index}
}
