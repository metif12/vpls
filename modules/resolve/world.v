module resolve

import modules.hir { Import, Index, Reference, TypeHint }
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

@[heap; noinit]
pub struct World {
mut:
	paths   map[string]int
	scopes  []Scope
	files   map[FileId]FileScope
	members MemberIndex
	aliases ValueTypes
}

pub fn World.new(inputs []ModuleInput) !&World {
	mut world := &World{}
	modules := inputs.sorted(a.path < b.path)
	for input in modules {
		world.add_module(input)!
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

fn (w &World) value_types(index &Index) ValueTypes {
	mut facts := []ValueFact{}
	for slot, hint in index.surface.types {
		fact := w.type_fact(index, slot, hint) or { continue }
		facts << ValueFact{ ...fact }
	}
	facts.sort(a.owner < b.owner)
	return ValueTypes{facts}
}

fn (w &World) type_fact(index &Index, slot int, hint TypeHint) ?ValueFact {
	if hint.qualifier.len == 0 && hint.name in builtin_types {
		return none
	}
	owner := index.ids[slot]
	context := TypeContext.from(index, owner) or { return none }
	item := index.surface.items[slot]
	if item.kind == .type_declaration && context.slots.len > 0 {
		return none
	}
	nominal := w.nominal_type(context, hint)?
	typ := ValueType{nominal, hint.shape}
	return ValueFact{owner, typ}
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

fn (w &World) nominal_type(context TypeContext, hint TypeHint) ?Nominal {
	if hint.name in context.slots && hint.qualifier.len == 0 {
		return none
	}
	if hint.qualifier in context.slots || hint.qualifier in ['C', 'JS'] {
		return none
	}
	if hint.qualifier.len > 0 {
		shadowed := w.lookup(context.file, hint.qualifier)
		if !shadowed.complete || shadowed.definitions.len > 0 {
			return none
		}
	}
	found := if hint.qualifier.len == 0 {
		w.unqualified(context.file, hint.name)
	} else {
		w.qualified(context.file, hint.qualifier, hint.name)
	}
	if !found.complete || found.definitions.len != 1 {
		return none
	}
	return Nominal.from(found.definitions[0])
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

@[params]
struct MemberQuery {
	module_id int       @[required]
	name      string    @[required]
	use       MemberUse @[required]
}

fn (w &World) member_definition(file FileId, receiver MemberReceiver,
	reference Reference, mut search MemberSearch) ?Definition {
	use := receiver.kind.member_use(reference.kind)?
	caller := w.files[file] or { return none }
	query := MemberQuery{
		module_id: caller.module
		name:      reference.name
		use:       use
	}
	direct := w.direct_member(receiver.typ, query)?
	mut selected := direct.selection
	promote := use in [.instance_value, .instance_call, .field]
	if promote && selected.rank != .primary {
		inherited := search.select(w, direct.scope, query)
		preferred := int(inherited.rank) > int(selected.rank)
		selected = if preferred { inherited } else { selected }
	}
	definition := selected.definition?
	return *definition
}

struct DirectMember {
	selection MemberSelection
	scope     MemberScopeId
}

fn (w &World) select_member(scope MemberScopeId,
	query MemberQuery) ?MemberSelection {
	entry := &w.members.scopes[scope.index]
	file := w.files[entry.owner.file] or { return none }
	external := query.use != .layout && query.module_id != file.module
	return entry.scope.select(query.name, external, query.use)
}

fn (w &World) direct_member(value ValueType, query MemberQuery) ?DirectMember {
	mut typ := value
	mut shape := typ.shape.dereferenced()
	if shape.head() != .nominal {
		return none
	}
	mut selected := MemberSelection{}
	mut scope := w.members.find(typ.nominal.owner)?
	for {
		candidate := w.select_member(scope, query)?
		preferred := int(candidate.rank) > int(selected.rank)
		selected = if preferred { candidate } else { selected }
		owner := typ.nominal.alias_owner() or { break }
		typ = w.aliases.get(owner)?
		shape = typ.shape.dereferenced()
		if shape.head() != .nominal {
			break
		}
		scope = w.members.find(typ.nominal.owner)?
	}
	fields := query.use in [.field, .layout]
	if fields && typ.nominal.kind != .aggregate {
		return none
	}
	return DirectMember{selected, scope}
}
