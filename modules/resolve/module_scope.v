module resolve

import modules.hir { Index }
import modules.project { ModulePath }

pub struct ModuleInput {
pub:
	path  ModulePath
	files []&Index
}

struct FileScope {
	module int
	index  &Index
mut:
	types    ValueTypes
	imports  []ImportEdge
	complete bool
}

struct ModuleScope {
	path    ModulePath
	imports &ImportScope
mut:
	symbols Scope
}

fn (mut w World) index_module(input ModuleInput, slot int) ! {
	files := input.files.sorted(a.file < b.file)
	for index in files {
		w.add_file(index, slot)!
	}
	w.modules[slot].symbols.index()
}

fn (mut w World) add_file(index &Index, module_id int) ! {
	if index.file in w.files {
		return error('a file may belong to only one module input')
	}
	mut contexts := []Context{cap: index.surface.items.len}
	mut file := FileScope{
		module:   module_id
		index:    index
		complete: true
	}
	for slot, item in index.surface.items {
		context := Context.for_item(item, contexts)
		module_scope := context.module && item.kind in containers
		contexts << Context{module_scope, context.modifiers}
		w.modules[module_id].symbols.declare(index, slot, context)
		file.import_item(slot, context)
	}
	w.files[index.file] = FileScope{ ...file }
}
