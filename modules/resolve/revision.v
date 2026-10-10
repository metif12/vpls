module resolve

import modules.hir { Index }
import modules.vfs { FileId }

struct ModuleDependency {
	module int
	next   int
}

struct ModuleDependencies {
mut:
	heads []int
	edges []ModuleDependency
}

pub fn (w &World) revise(inputs []ModuleInput) !&World {
	modules := inputs.sorted(a.path.identity() < b.path.identity())
	if !w.same_namespace(modules) { return World.new(inputs) }
	files := w.revised_files(modules) or { return w.rebuild(modules) }
	return &World{ ...w, files: files }
}

fn (w &World) same_namespace(modules []ModuleInput) bool {
	if modules.len != w.modules.len { return false }
	for slot, input in modules {
		if input.path != w.modules[slot].path { return false }
	}
	return true
}

fn (w &World) revised_files(modules []ModuleInput) ?map[FileId]FileScope {
	mut files := map[FileId]FileScope{}
	files.reserve(u32(w.files.len))
	for slot, input in modules {
		if !w.revise_module(input, slot, mut files) { return none }
	}
	return if files.len == w.files.len { files } else { none }
}

fn (w &World) revise_module(input ModuleInput, slot int,
	mut files map[FileId]FileScope) bool {
	for index in input.files {
		if index.file in files { return false }
		previous := w.matching_file(index, slot) or { return false }
		files[index.file] = FileScope{ ...previous, index: index }
	}
	return true
}

fn (w &World) module_matches(input ModuleInput, slot int) bool {
	for index in input.files {
		w.matching_file(index, slot) or { return false }
	}
	return true
}

fn (w &World) matching_file(index &Index, slot int) ?FileScope {
	previous := w.files[index.file] or { return none }
	if previous.module != slot { return none }
	if !previous.index.same_declarations(index) { return none }
	return previous
}

fn (w &World) rebuild(modules []ModuleInput) !&World {
	mut counts := []int{len: w.modules.len}
	for _, file in w.files {
		counts[file.module]++
	}
	mut next := &World{ ...w, modules: w.modules.clone(), files: {} }
	mut capacity := 0
	for input in modules {
		capacity += input.files.len
	}
	next.files.reserve(u32(capacity))
	mut changed := []bool{len: modules.len}
	for slot, input in modules {
		same_size := input.files.len == counts[slot]
		changed[slot] = !same_size || !w.module_matches(input, slot)
		if changed[slot] {
			next.modules[slot].symbols = Scope{}
			next.index_module(input, slot)!
		} else if !w.revise_module(input, slot, mut next.files) {
			return error('a file may belong to only one module input')
		}
	}
	affected := next.dependents(changed)
	for id, file in next.files {
		if !affected[file.module] { continue }
		types := next.value_types(file.index)
		next.files[id] = FileScope{ ...file, types: types }
	}
	mut aliases := AliasGraph.new(next)
	next.aliases = aliases.resolved()
	next.members = w.members.revise(next, affected)
	return next
}

fn (w &World) same_facts(other &World) bool {
	if w.modules.data != other.modules.data { return false }
	if w.members.scopes.data != other.members.scopes.data {
		return false
	}
	return w.aliases.facts.data == other.aliases.facts.data
}

fn (w &World) dependents(changed []bool) []bool {
	mut dependencies := ModuleDependencies{
		heads: []int{len: w.modules.len}
	}
	for importer, module_scope in w.modules {
		builtin := module_scope.imports.targets['builtin'] or { continue }
		dependencies.link(importer, builtin)
	}
	for _, file in w.files {
		dependencies.imports(file, w.modules[file.module].imports)
	}
	mut affected := changed.clone()
	mut pending := []int{cap: changed.len}
	for module_id, dirty in changed {
		if dirty { pending << module_id }
	}
	mut cursor := 0
	for cursor < pending.len {
		dependencies.propagate(pending[cursor], mut affected, mut pending)
		cursor++
	}
	return affected
}

fn (mut d ModuleDependencies) link(importer int, imported int) {
	d.edges << ModuleDependency{importer, d.heads[imported]}
	d.heads[imported] = d.edges.len
}

fn (mut d ModuleDependencies) imports(file FileScope, scope &ImportScope) {
	for edge in file.imports {
		imported := scope.targets[edge.spec.path] or { continue }
		d.link(file.module, imported)
	}
}

fn (d &ModuleDependencies) propagate(module_id int,
	mut affected []bool, mut pending []int) {
	mut link := d.heads[module_id]
	for link > 0 {
		edge := d.edges[link - 1]
		link = edge.next
		if affected[edge.module] { continue }
		affected[edge.module] = true
		pending << edge.module
	}
}
