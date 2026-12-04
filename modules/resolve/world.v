module resolve

import modules.sequence { PageWrite, Pages }
import modules.hir { Index }
import modules.project { Module, ModulePath }
import modules.task { Control }
import modules.lexer { Identifier }
import modules.vfs { FileId }

interface FileIdentity {
	file_id() FileId
}

interface IndexInputs {
	index(slot int) &Index
}

struct Indexes[R] {
	rows R
}

fn (s &Indexes[R]) index(slot int) &Index {
	source := $if R is $array {
		s.rows[slot]
	} $else {
		s.rows.at(slot)
	}
	$if source is &hir.Index {
		return source
	} $else {
		return source.index()
	}
}

@[heap; noinit]
struct DeclarationKey {}

@[heap]
struct WorldFacts {
	declarations &DeclarationKey = &DeclarationKey{}
mut:
	names           []?&Scope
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
	facts   &WorldFacts @[required]
	modules []ModuleScope
	imports project.ModuleImports
	slots   map[FileId]FileSlot
	ids     []FileId
	inputs  IndexInputs @[required]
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
	if w.inputs is Indexes[Pages[T]] { return w.inputs.rows.at(slot.input) }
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

struct ModuleScope {
	start int
	end   int
	path  ModulePath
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
	if inputs.len == 0 { return w }
	if w.inputs !is Indexes[Pages[T]] {
		return error('incompatible snapshot input')
	}
	mut updates := []PageWrite[T]{cap: inputs.len}
	mut next := &World{ ...w }
	batch := Indexes[[]T]{inputs}
	for offset, source in inputs {
		index := batch.index(offset)
		slot := w.slots[index.file] or { return error('unknown file') }
		updates << PageWrite[T]{slot.input, source}
		if w.inputs.index(slot.input).same_declarations(index) { continue }
		if next.same_declarations(w) {
			next.facts = &WorldFacts{ names: w.facts.names.clone() }
		}
		next.facts.names[slot.module] = none
	}
	rows := w.inputs.rows.update(mut updates)!
	next.inputs = Indexes[Pages[T]]{rows}
	return next
}

pub fn World.new[T](modules []Module[T], previous ?&World) !&World {
	imports := project.ModuleImports.from(modules)!
	rows := Pages.from(...modules.map(it.files))
	facts := &WorldFacts{ names: []?&Scope{len: modules.len, init: none} }
	mut world := &World{
		facts:   facts
		imports: imports
		modules: []ModuleScope{cap: modules.len}
		ids:     []FileId{cap: rows.len}
		inputs:  Indexes[Pages[T]]{rows}
	}
	world.slots.reserve(u32(rows.len))
	for group in modules { world.register(group)! }
	prior := previous or { return world }
	for module_id, cached in prior.facts.names {
		names := cached or { continue }
		slot := world.matching_module(prior, module_id) or { continue }
		world.facts.names[slot] = names
	}
	return world
}

fn (mut w World) register[T](group Module[T]) ! {
	start := w.ids.len
	module_slot := w.modules.len
	for source in group.files {
		slot := w.ids.len
		id := $if T is FileIdentity {
			source.file_id()
		} $else {
			w.inputs.index(slot).file
		}
		if id in w.slots { return error('duplicate project source') }
		w.slots[id] = FileSlot{slot, module_slot}
		w.ids << id
	}
	w.modules << ModuleScope{start, w.ids.len, group.path}
}

fn (w &World) matching_module(before &World, module_id int) ?int {
	prior := before.modules[module_id]
	files := before.ids[prior.start..prior.end]
	first := files[0] or { return none }
	target := w.slots[first] or { return none }.module
	group := w.modules[target]
	if files.len != group.end - group.start { return none }
	if prior.path.identity() != group.path.identity() { return none }
	for offset, id in files {
		slot := w.slots[id] or { return none }
		if slot.module != target { return none }
		old := before.inputs.index(prior.start + offset)
		if !old.same_declarations(w.inputs.index(slot.input)) { return none }
	}
	return target
}

pub fn (w &World) import_path(file FileId, target FileId) ?string {
	caller := w.scope(file)?
	module_id := w.slots[target] or { return none }.module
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
	scope := w.symbols(target) or { return incomplete_scope }
	return scope.resolve(name, true)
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
	if home {
		scope := w.symbols(file.module) or { return incomplete_scope }
		result = scope.resolve(name, false)
	}
	for edge in file.index.surface.imports {
		if alias.len > 0 && alias != edge.alias { continue }
		if alias.len == 0 && name !in edge.symbols { continue }
		if edge.conditional { return incomplete_scope }
		result = result.merge(w.imported(file.module, edge.path, name))
	}
	return result
}

fn (w &World) symbols(slot int) ?&Scope {
	mut facts := w.facts
	if names := facts.names[slot] { return names }
	module_scope := w.modules[slot]
	mut capacity := 0
	for input in module_scope.start .. module_scope.end {
		if w.control.checkpoint(0) { return none }
		capacity += w.inputs.index(input).surface.top_names
	}
	mut scope := &Scope{ entries: []ScopeEntry{cap: capacity} }
	scope.heads.reserve(u32(capacity))
	for input in module_scope.start .. module_scope.end {
		if w.control.checkpoint(0) { return none }
		scope.include(w.inputs.index(input))
	}
	facts.names[slot] = scope
	return scope
}
