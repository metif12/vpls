module resolve

import modules.hir { DefId, Import, Index, Span }
import modules.vfs { FileId }

pub struct ModuleInput {
pub:
	path  string
	files []&Index
}

struct ImportEdge {
	slot        int
	conditional bool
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
	paths   map[string]int
	scopes  []Scope
	files   map[FileId]FileScope
	members MemberIndex
}

pub fn World.new(inputs []ModuleInput) !&World {
	mut world := &World{}
	modules := inputs.sorted(a.path < b.path)
	for input in modules {
		world.add_module(input)!
	}
	for id, file in world.files {
		types := ValueTypes.new(world, file.index)
		world.files[id] = FileScope{ ...file, types: types }
	}
	world.members = MemberIndex.new(world)
	return world
}

fn (mut w World) add_module(input ModuleInput) ! {
	if input.path.len == 0 || input.path in w.paths {
		return error('module paths must be nonempty and unique')
	}
	module_id := w.scopes.len
	w.paths[input.path] = module_id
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

fn (mut f FileScope) import_item(slot int, context Context) {
	item := f.index.surface.items[slot]
	if !context.module || item.kind != .import_declaration {
		return
	}
	if slot !in f.index.surface.imports {
		f.complete = false
		return
	}
	f.complete = f.complete && f.index.surface.imports[slot].complete
	f.imports << ImportEdge{slot, context.modifiers.has(.conditional)}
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

pub fn (w &World) qualified(file FileId, alias string, name string) Resolution {
	scope := if found := w.files[file] {
		found
	} else {
		return Resolution{ complete: false }
	}
	mut result := Resolution{ complete: scope.complete }
	qualifier := alias.trim_string_left('@')
	if qualifier.len == 0 || qualifier == '_' {
		return result
	}
	w.imported(scope, qualifier, name.trim_string_left('@'), mut result)
	return result
}

fn (w &World) imported(file FileScope, alias string, name string,
	mut result Resolution) {
	for edge in file.imports {
		imported := file.index.surface.imports[edge.slot]
		w.exported(imported, alias, name, edge.conditional, mut result)
	}
}

fn (w &World) exported(imported Import, alias string, name string,
	conditional bool, mut result Resolution) {
	matches := if alias.len == 0 {
		name in imported.symbols
	} else {
		alias == imported.alias
	}
	if !matches {
		return
	}
	result.complete = result.complete && !conditional
	if module_id := w.paths[imported.path] {
		w.scopes[module_id].collect(name, true, conditional, mut result)
		return
	}
	result.complete = false
}

pub fn (w &World) selection(id DefId) ?Span {
	return if file := w.files[id.item.file] {
		file.index.selection(id)
	} else {
		none
	}
}

fn (w &World) unqualified(file FileId, name string) Resolution {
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
