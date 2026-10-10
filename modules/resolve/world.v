module resolve

import modules.lexer { Identifier }
import modules.vfs { FileId }

@[heap; noinit]
pub struct World {
mut:
	modules []ModuleScope
	files   map[FileId]FileScope
	members MemberIndex
	aliases ValueTypes
}

pub fn World.new(inputs []ModuleInput) !&World {
	modules := inputs.sorted(a.path.identity() < b.path.identity())
	mut paths := map[string]int{}
	paths.reserve(u32(modules.len))
	mut count := 0
	for slot, input in modules {
		input.path.register(mut paths, slot)!
		count += input.files.len
	}
	mut world := &World{ modules: []ModuleScope{cap: modules.len} }
	world.files.reserve(u32(count))
	namespace := &ImportScope{paths}
	for slot, input in modules {
		bindings := if input.path is string {
			namespace
		} else {
			targets := input.path.bind(paths)!
			&ImportScope{targets}
		}
		world.modules << ModuleScope{ path: input.path, imports: bindings }
		world.index_module(input, slot)!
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

pub fn (w &World) lookup(file FileId, name string) Resolution {
	mut result := Resolution{}
	if scope := w.files[file] {
		key := Identifier.unescape(name)
		result.complete = scope.complete
		w.modules[scope.module].symbols.collect(key, false, false, mut result)
		w.imported(scope, '', key, mut result)
		return result
	}
	return Resolution{ complete: false }
}
