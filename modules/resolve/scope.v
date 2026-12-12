module resolve

import modules.project
import modules.ast { DeclarationKind }
import modules.hir {
	SymbolId,
	Index,
	Item,
	ItemId,
	Modifiers,
}
import modules.lexer { Identifier }
import modules.sequence { SortedStrings }
import modules.vfs { FileId }

pub struct Definition {
pub:
	id        SymbolId
	kind      DeclarationKind
	modifiers Modifiers
}

pub fn (d Definition) is_type() bool {
	return Nominal.from(d) != none
}

fn (d Definition) importable() bool {
	return d.kind == .function || d.is_type()
}

fn Definition.collect[T](mut scope T, index &Index, slot int) {
	item := index.surface.items[slot]
	if item.kind == .comptime_for { scope.complete = false }
	if item.modifiers.has(.method) { return }
	kind := DeclarationKind.from(item.kind) or { return }
	owner := index.id(slot)
	for ordinal, name in item.names {
		if name == '_' || name.contains('.') { continue }
		id := SymbolId{.declaration, ordinal, owner}
		definition := Definition{id, kind, item.modifiers}
		scope.append(name, definition)
	}
}

pub fn (w &World) check_rename_scope(file FileId, symbol SymbolId,
	name Identifier) ! {
	owner := w.scope(symbol.owner.file) or { return error('missing declaration') }
	item := owner.index.item(symbol.owner) or { return error('stale declaration') }
	scope := w.scope(file) or { return error('missing rename input') }
	original := item.names[symbol.slot]
	if original == name.text { return }
	siblings := if item.parent < 0 {
		scope.module == owner.module
	} else {
		file == symbol.owner.file
	}
	if siblings {
		items := scope.index.surface.items
		taken := items.any(name.text in it.names && item.shares_namespace(it))
		if taken { return error('name already declared in the same scope') }
	}
	if item.parent >= 0 || item.method != none { return }
	visible := w.lookup(file, original)
	if visible !is Definition || visible.id != symbol { return }
	if w.lookup(file, name.name) != missing_name {
		return error('rename would conflict with a visible declaration')
	}
}

type InvalidImport = string

struct MissingExport {
	alias string
}

struct MissingMember {
	owner string
}

enum MissingName {
	value
	type_name
	function
}

type ReferenceTarget = hir.SymbolId
	| InvalidImport
	| MissingExport
	| MissingMember
	| MissingName

pub enum Unresolved {
	missing
	ambiguous
	incomplete
}

enum Visibility {
	local
	exported
}

struct ModuleName {
	name       string
	slot       int
	visibility Visibility
}

fn (m ModuleName) member(world &World, name string) Resolution {
	scope := world.symbols(m.slot) or { return incomplete_scope }
	return scope.resolve(name, m.visibility)
}

pub type Resolution = Definition | ModuleName | Unresolved

fn (r Resolution) merge(other Resolution) Resolution {
	if r == incomplete_scope || other == incomplete_scope {
		return incomplete_scope
	}
	if r == missing_name { return other }
	if other == missing_name { return r }
	return ambiguous_name
}

pub const missing_name = Resolution(Unresolved.missing)

pub const ambiguous_name = Resolution(Unresolved.ambiguous)

pub const incomplete_scope = Resolution(Unresolved.incomplete)

struct ModuleBinding {
mut:
	local    Resolution = missing_name
	exported Resolution = missing_name
}

struct Scope {
mut:
	ordered    SortedStrings
	methods    map[string][]ItemId
	entries    map[string]Definition
	duplicates map[string]ModuleBinding
	complete   bool = true
}

fn (mut s Scope) include(index &Index) {
	for slot, item in index.surface.items {
		if item.modifiers.has(.scoped) { continue }
		Definition.collect(mut s, index, slot)
		receiver := item.nominal_receiver() or { continue }
		mut methods := s.methods[receiver] or { []ItemId{} }
		methods << index.id(slot)
		s.methods[receiver] = methods
	}
}

fn (d Definition) visible(visibility Visibility) Resolution {
	if visibility == .exported && !d.modifiers.has(.exported) {
		return missing_name
	}
	if d.modifiers.has(.conditional) { return incomplete_scope }
	return d
}

fn (mut s Scope) append(name string, definition Definition) {
	key := Identifier.unescape(name)
	first := s.entries[key] or {
		s.entries[key] = definition
		return
	}
	mut binding := s.duplicates[key] or {
		ModuleBinding{first.visible(.local), first.visible(.exported)}
	}
	binding.local = binding.local.merge(definition.visible(.local))
	public := definition.visible(.exported)
	binding.exported = binding.exported.merge(public)
	s.duplicates[key] = binding
}

fn (s &Scope) resolve(name string, visibility Visibility) Resolution {
	if !s.complete { return incomplete_scope }
	if binding := s.duplicates[name] {
		if visibility == .local { return binding.local }
		return binding.exported
	}
	found := s.entries[name] or { return missing_name }
	return found.visible(visibility)
}

fn (mut s Scope) matching(prefix string) []string {
	s.ordered.load_keys(s.entries)
	return s.ordered.prefixed(prefix)
}

fn (s &Scope) receiver_methods(item &Item) []ItemId {
	if item.names.len != 1 { return [] }
	name := Identifier.unescape(item.names[0])
	return s.methods[name] or { []ItemId{} }
}

fn (s &Scope) declared_type(index &Index, slot int) ?Nominal {
	item := &index.surface.items[slot]
	kind := NominalKind.owner(item.kind)?
	if item.parent >= 0 || item.names.len != 1 { return none }
	if item.modifiers.has(.incomplete) { return none }
	if item.parameters?.names.len != 0 { return none }
	name := Identifier.unescape(item.names[0])
	decl := s.resolve(name, .local)
	owner := index.id(slot)
	if decl !is Definition || decl.id.owner != owner { return none }
	return Nominal{owner, kind}
}

struct FileScope {
	world  &World
	module int
	index  &Index
}

fn (file FileScope) lookup(name string) Resolution {
	binding := file.binding(name)
	if binding != missing_name && binding !is ModuleName { return binding }
	scope := file.world.globals(file.module) or { return incomplete_scope }
	found := scope.resolve(name, .local)
	return if found == missing_name { binding } else { found }
}

fn (file FileScope) binding(name string) Resolution {
	surface := file.index.surface
	if !surface.imports_complete { return incomplete_scope }
	mut selected := missing_name
	for slot in surface.selected[name] {
		selected = selected.merge(file.module_for(surface.imports[slot]))
	}
	imported := if selected is ModuleName {
		selected.member(file.world, name)
	} else {
		selected
	}
	found := file.select(name, imported)
	if name in ['', '_', 'C', 'JS'] { return found }
	if found is Definition && found.kind != .global { return found }
	if found is Unresolved && found != .missing { return found }
	mut qualifier := missing_name
	if surface.module_name == name {
		qualifier = ModuleName{name, file.module, .local}
	}
	for slot in surface.aliases[name] {
		edge := surface.imports[slot]
		target := file.module_for(edge)
		if target == qualifier { continue }
		qualifier = qualifier.merge(target)
	}
	return if qualifier == missing_name { found } else { qualifier }
}

fn (file FileScope) namespace(name string, types ?TypeContext) ?ModuleName {
	surface := file.index.surface
	if name != surface.module_name && name !in surface.aliases {
		return none
	}
	if context := types {
		if context.parameter(name) != none { return none }
	}
	found := file.binding(name)
	if found is ModuleName { return found }
	return none
}

fn (file FileScope) module_for(edge &hir.Import) Resolution {
	if edge.guard != '' {
		path := file.world.modules[file.module].path
		if path !is project.ResolvedModule { return incomplete_scope }
		active := path.conditions[edge.guard] or { return incomplete_scope }
		if !active { return missing_name }
	}
	slot := file.world.imports.bindings[file.module][edge.path] or {
		return incomplete_scope
	}
	return ModuleName{edge.alias, slot, .exported}
}

fn (file FileScope) select(name string, imported Resolution) Resolution {
	scope := file.world.symbols(file.module) or { return incomplete_scope }
	home := scope.resolve(name, .local)
	if imported !is Definition { return home.merge(imported) }
	if !imported.importable() { return home }
	if home !is Definition { return home.merge(imported) }
	if home.id.owner.file == file.index.file { return ambiguous_name }
	if home.is_type() && imported.is_type() { return imported }
	if home.kind == .function && imported.kind == .function { return home }
	return ambiguous_name
}

fn (file FileScope) unqualified(name string) Resolution {
	found := file.lookup(name)
	if found != missing_name { return found }
	return file.world.imported(file.module, 'builtin', name)
}

fn (w &World) globals(module_id int) ?&Scope {
	resolved := w.modules[module_id].path is project.ResolvedModule
	key := if resolved { w.modules.len } else { module_id }
	mut facts := w.facts
	if cached := facts.globals[key] { return cached }
	providers := if resolved {
		w.imports.providers
	} else {
		w.indexed_links()?.linked(module_id)
	}
	mut scope := &Scope{}
	for slot in providers { w.modules[slot].collect_globals(w, mut scope)? }
	facts.globals[key] = scope
	return scope
}

fn (group ModuleScope) collect_globals(world &World, mut scope Scope) ? {
	for input in group.start .. group.end {
		if world.control.checkpoint(0) { return none }
		index := world.inputs.index(input)
		for slot in index.surface.globals {
			Definition.collect(mut scope, index, slot)
		}
	}
}

fn (w &World) indexed_links() ?&project.ModuleImports {
	mut facts := w.facts
	if graph := facts.indexed_links { return graph }
	mut graph := project.ModuleImports.new(w.modules.len)
	for slot in 0 .. w.modules.len { w.link_sources(slot, mut graph)? }
	facts.indexed_links = &graph
	return &graph
}

fn (w &World) link_sources(slot int, mut graph project.ModuleImports) ? {
	group := w.modules[slot]
	targets := w.imports.bindings[slot]
	if builtin := targets['builtin'] { graph.connect(slot, builtin) }
	mut provider := false
	for input in group.start .. group.end {
		if w.control.checkpoint(input) { return none }
		surface := w.inputs.index(input).surface
		provider = provider || surface.globals.len > 0
		for edge in surface.imports {
			if edge.guard != '' { continue }
			target := targets[edge.path] or { continue }
			graph.connect(slot, target)
		}
	}
	if provider { graph.providers << slot }
}
