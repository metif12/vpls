module resolve

import modules.hir { Index }
import modules.vfs { FileId }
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

@[heap; noinit]
pub struct World {
mut:
	imports []map[string]int
	scopes  []Scope
	files   map[FileId]FileScope
	members MemberIndex
	aliases ValueTypes
}

pub fn World.new(inputs []ModuleInput) !&World {
	modules := inputs.sorted(a.path.identity() < b.path.identity())
	mut paths := map[string]int{}
	mut world := &World{}
	for index, item in modules {
		item.path.register(mut paths, index)!
		world.add_module(item)!
	}
	for item in modules {
		world.imports << item.path.bind(paths)!
	}
	for id, file in world.files {
		types := world.value_types(file.index)
		world.files[id] = FileScope{ ...file, types: types }
	}
	mut aliases := AliasGraph.new(world)
	world.aliases = aliases.resolved()
	world.members = MemberIndex.new(world)
	return world
}

fn (mut w World) add_module(input ModuleInput) ! {
	module_id := w.scopes.len
	w.scopes << Scope{}
	files := input.files.sorted(a.file < b.file)
	for index in files {
		w.add_file(index, module_id)!
	}
	w.scopes[module_id].index()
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
		w.scopes[module_id].declare(index, slot, context)
		file.import_item(slot, context)
	}
	w.files[index.file] = FileScope{ ...file }
}

pub fn (w &World) lookup(file FileId, name string) Resolution {
	mut result := Resolution{}
	if scope := w.files[file] {
		key := name.trim_string_left('@')
		result.complete = scope.complete
		w.scopes[scope.module].collect(key, false, false, mut result)
		w.imported(scope, '', key, mut result)
		return result
	}
	return Resolution{ complete: false }
}
