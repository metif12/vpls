module resolve

import modules.sequence { PageWrite, Pages, deduplicate }
import modules.hir { Index }
import modules.project { Module, ModulePath }
import modules.task { Control }
import modules.lexer { Identifier }
import modules.vfs { FileId }

interface IndexInputs {
	index(slot int) &Index
}

@[heap; noinit]
struct DeclarationKey {}

@[heap]
struct WorldFacts {
	declarations &DeclarationKey = &DeclarationKey{}
mut:
	checking_bounds []hir.ItemId
	catalog         ?&TypeCatalog
	types           map[&hir.Item]&TypeFact
	members         &MemberIndex = &MemberIndex{}
}

@[heap; noinit]
pub struct World {
pub:
	control Control
mut:
	facts   &WorldFacts = &WorldFacts{}
	modules []ModuleScope
	imports project.ModuleImports
	slots   map[FileId]FileSlot
	ids     []FileId
	inputs  IndexInputs = Inputs[&Index]{}
}

pub fn (w &World) same_declarations(other &World) bool {
	return voidptr(w.facts) == voidptr(other.facts)
}

pub fn (w &World) with_control(control Control) &World {
	if control.token == none && w.control.token == none { return w }
	return &World{ ...w, control: control }
}

pub fn (w &World) input[T](file FileId) ?T {
	slot := w.slots[file] or { return none }
	if w.inputs is Inputs[T] { return w.inputs.values.at(slot.input) }
	return none
}

pub fn (w &World) lookup(file FileId, name string) Resolution {
	scope := w.scope(file) or { return incomplete_scope }
	if !scope.index.surface.imports_complete { return incomplete_scope }
	key := Identifier.unescape(name)
	return w.resolve_name(scope, '', key)
}

pub fn (w &World) file_ids(module_file ?FileId) []FileId {
	file := module_file or { return w.ids }
	slot := w.slots[file] or { return [] }
	group := w.modules[slot.module]
	return w.ids[group.start..group.end]
}

pub fn (w &World) consumers(file FileId) []FileId {
	input := w.slots[file] or { return [] }
	mut modules := [input.module]
	w.imports.extend(mut modules, .consumers)
	if modules.len == w.modules.len { return w.ids }
	mut ids := []FileId{}
	for slot in modules {
		group := w.modules[slot]
		ids << w.ids[group.start..group.end]
	}
	return ids
}

pub fn (w &World) contains(file FileId) bool {
	return file in w.slots
}

struct FileSlot {
	input  int
	module int
}

struct FileScope {
	module int
	index  &Index
}

fn (w &World) scope(file FileId) ?FileScope {
	slot := w.slots[file] or { return none }
	input := w.inputs.index(slot.input)
	return FileScope{slot.module, input}
}

pub fn (w &World) refresh[T](inputs []T) !&World {
	if inputs.len == 0 {
		return w
	}
	if w.inputs !is Inputs[T] { return error('incompatible snapshot input') }
	current := w.inputs as Inputs[T]
	mut updates := []PageWrite[T]{cap: inputs.len}
	mut changed := []int{}
	for source in inputs {
		index := input_index(source)
		slot := w.slots[index.file] or { return error('unknown file') }
		updates << PageWrite[T]{slot.input, source}
		previous := input_index(current.values.at(slot.input))
		if previous.same_declarations(index) { continue }
		changed << slot.module
	}
	pages := Inputs[T]{current.values.update(mut updates)!}
	if changed.len == 0 {
		return &World{ ...w, inputs: pages }
	}
	mut next := &World{
		...w
		inputs: pages
		facts:  &WorldFacts{}
	}
	next.modules = w.modules.clone()
	changed.sort()
	deduplicate(mut changed)
	for slot in changed {
		next.modules[slot].names = &ModuleNames{}
	}
	return next
}

fn (mut w World) register_inputs[T](module_slot int, files []T) ! {
	for source in files {
		id := input_index(source).file
		if id in w.slots { return error('duplicate project source') }
		w.slots[id] = FileSlot{w.ids.len, module_slot}
		w.ids << id
	}
}

pub fn World.new[T](modules []Module[T], previous ?&World) !&World {
	imports := project.ModuleImports.from(modules)!
	mut count := 0
	for group in modules { count += group.files.len }
	mut world := &World{
		imports: imports
		modules: []ModuleScope{cap: modules.len}
		ids:     []FileId{cap: count}
	}
	world.slots.reserve(u32(count))
	mut files := []T{cap: count}
	for slot, input in modules {
		start := files.len
		world.register_inputs(slot, input.files)!
		files << input.files
		names := ModuleNames.reuse(previous, input)
		scope := ModuleScope{start, files.len, input.path, names}
		world.modules << scope
	}
	world.inputs = Inputs[T]{Pages.from(files)}
	return world
}

pub fn (w &World) import_path(file FileId, target FileId) ?string {
	caller := w.scope(file)?
	module_id := w.scope(target)?.module
	imports := w.imports.bindings[caller.module]
	for edge in caller.index.surface.imports {
		id := imports[edge.path] or { continue }
		if id == module_id { return edge.path }
	}
	path := w.modules[module_id].path
	if path is project.ResolvedModule && path.import_path != '' {
		return path.import_path
	}
	return none
}

fn (w &World) imported(caller int, path string, name string) Resolution {
	target := w.imports.bindings[caller][path] or { return incomplete_scope }
	return w.symbols(target).resolve(name, true)
}

pub fn (w &World) import_file(file FileId, path string) ?FileId {
	caller := w.slots[file] or { return none }
	target := w.imports.bindings[caller.module][path] or { return none }
	group := w.modules[target]
	if group.start == group.end { return none }
	return w.ids[group.start]
}

pub fn (w &World) qualified(file FileId, alias string, name string) Resolution {
	scope := w.scope(file) or { return incomplete_scope }
	if !scope.index.surface.imports_complete { return incomplete_scope }
	qualifier := Identifier.unescape(alias)
	if qualifier.len == 0 || qualifier == '_' { return missing_name }
	return w.resolve_name(scope, qualifier, Identifier.unescape(name))
}

fn (w &World) unqualified(file FileId, name string) Resolution {
	result := w.lookup(file, name)
	if result != missing_name { return result }
	scope := w.scope(file) or { return result }
	return w.imported(scope.module, 'builtin', name)
}

fn (w &World) resolve_name(file FileScope, alias string,
	name string) Resolution {
	mut result := Resolution(missing_name)
	home := alias == '' || alias == file.index.surface.module_name
	if home { result = w.symbols(file.module).resolve(name, false) }
	for edge in file.index.surface.imports {
		if alias.len > 0 && alias != edge.alias { continue }
		if alias.len == 0 && name !in edge.symbols { continue }
		if edge.conditional { return incomplete_scope }
		result = result.merge(w.imported(file.module, edge.path, name))
	}
	return result
}

fn (w &World) symbols(slot int) &Scope {
	module_scope := w.modules[slot]
	mut names := module_scope.names
	if value := names.value { return value }
	mut capacity := 0
	for input in module_scope.start .. module_scope.end {
		capacity += w.inputs.index(input).surface.top_names
	}
	mut scope := &Scope{ entries: []ScopeEntry{cap: capacity} }
	scope.heads.reserve(u32(capacity))
	for input in module_scope.start .. module_scope.end {
		scope.include(w.inputs.index(input))
	}
	names.value = scope
	return scope
}

struct Inputs[T] {
	values Pages[T]
}

fn (s Inputs[T]) index(slot int) &Index {
	return input_index(s.values.at(slot))
}

fn input_index[T](input T) &Index {
	$if T is &hir.Index {
		return input
	} $else {
		return input.index()
	}
}

struct ModuleScope {
	start int
	end   int
	path  ModulePath
mut:
	names &ModuleNames
}

@[heap]
struct ModuleNames {
mut:
	value ?&Scope
}

fn ModuleNames.reuse[T](previous ?&World, group Module[T]) &ModuleNames {
	w := previous or { return &ModuleNames{} }
	first := group.files[0] or { return &ModuleNames{} }
	entry := w.slots[input_index(first).file] or { return &ModuleNames{} }
	module_id := entry.module
	prior := w.modules[module_id]
	if group.files.len != prior.end - prior.start { return &ModuleNames{} }
	if group.path.identity() != prior.path.identity() { return &ModuleNames{} }
	for source in group.files {
		index := input_index(source)
		slot := w.slots[index.file] or { return &ModuleNames{} }
		if slot.module != module_id { return &ModuleNames{} }
		prior_index := w.inputs.index(slot.input)
		if !prior_index.same_declarations(index) { return &ModuleNames{} }
	}
	return prior.names
}
