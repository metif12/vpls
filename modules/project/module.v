module project

import modules.sequence { SortedStrings }
import modules.ast { ImportSummary }

pub struct Module[T] {
pub:
	path  ModulePath
	files []T
}

struct ModuleLayout {
	base string
pub:
	subdirs []string
}

fn (l ModuleLayout) owner(path string) ModuleLayout {
	if path == l.base || l.subdirs.any(SourceRoot(it).contains(path)) {
		return l
	}
	return ModuleLayout{ base: path }
}

@[noinit]
pub struct ResolvedModule {
	ModuleLayout
pub:
	targets     []Directory
	import_path string
}

pub type ModulePath = ResolvedModule | string

pub fn (p ModulePath) identity() string {
	return match p {
		string { p }
		ResolvedModule { p.base }
	}
}

fn (p ResolvedModule) bindings(modules map[string]int) !map[string]int {
	mut bindings := map[string]int{}
	for target in p.targets {
		id := modules[target.path] or {
			return error('unknown import target: ${target.path}')
		}
		bindings[target.module_path] = id
	}
	return bindings
}

pub struct ModuleImports {
pub:
	bindings []map[string]int
mut:
	imports [][]int
	callers [][]int
}

pub fn ModuleImports.from[T](modules []Module[T]) !ModuleImports {
	mut paths := map[string]int{}
	for slot, group in modules {
		path := group.path.identity()
		if path == '' || path in paths {
			return error('module paths must be nonempty and unique')
		}
		paths[path] = slot
	}
	global_scope := modules.len
	mut graph := ModuleImports{
		bindings: []map[string]int{cap: modules.len}
		imports:  [][]int{len: modules.len + 1}
		callers:  [][]int{len: modules.len + 1}
	}
	for from, group in modules {
		path := group.path
		if path is string {
			graph.bindings << paths
			graph.connect(from, global_scope)
			continue
		}
		names := (path as ResolvedModule).bindings(paths)!
		graph.bindings << names
		for _, to in names { graph.connect(from, to) }
	}
	if graph.callers[global_scope].len > 0 {
		for slot in 0 .. modules.len { graph.connect(global_scope, slot) }
	}
	return graph
}

fn (mut g ModuleImports) connect(from int, to int) {
	g.imports[from] << to
	g.callers[to] << from
}

pub fn (g &ModuleImports) extend(mut queue []int, scope Reachability) {
	edges := if scope == .consumers { g.callers } else { g.imports }
	mut reached := []bool{len: edges.len}
	for root in queue { reached[root] = true }
	for cursor := 0; cursor < queue.len; cursor++ {
		neighbors := edges[queue[cursor]]
		for next in neighbors {
			if reached[next] { continue }
			reached[next] = true
			queue << next
		}
	}
	global_scope := g.bindings.len
	if reached[global_scope] { queue.delete(queue.index(global_scope)) }
}

pub type ModuleSet = []Module[string]

fn ModuleSet.coalesce(groups []ModuleSet) []ModuleSet {
	if groups.len < 2 { return groups }
	mut modules := map[string]Module[string]{}
	for group in groups {
		for input in group {
			path := input.path.identity()
			if path in modules && modules[path] != input { return groups }
			modules[path] = input
		}
	}
	return [ModuleSet(modules.values())]
}

fn (modules ModuleSet) graph() !ModuleGraph {
	imports := ModuleImports.from(modules)!
	mut owners := map[string]int{}
	for slot, group in modules {
		for uri in group.files { owners[uri] = slot }
	}
	return ModuleGraph{imports, owners, modules}
}

pub struct ModuleGraph {
	imports ModuleImports
	owners  map[string]int
pub:
	modules ModuleSet
}

pub fn (g &ModuleGraph) import_uri(uri string, path string) ?string {
	caller := g.owners[uri] or { return none }
	target := g.imports.bindings[caller][path] or { return none }
	return g.modules[target].files[0] or { none }
}

pub enum Reachability {
	dependencies
	consumers
}

pub fn (g &ModuleGraph) reachable(uri string, scope ?Reachability) ?ModuleSet {
	slot := g.owners[uri] or { return none }
	direction := scope or { return g.modules }
	mut required := [slot]
	if direction == .consumers { g.imports.extend(mut required, direction) }
	g.imports.extend(mut required, .dependencies)
	required.sort()
	return required.map(g.modules[it])
}

pub struct WorkspaceFile {
pub:
	imports  &ImportSummary = ast.no_imports
	contexts int
	slot     int
}

pub fn (f WorkspaceFile) context() ?int {
	return if f.contexts == 1 { f.slot } else { none }
}

pub struct WorkspaceGraph {
	SourceSelection
pub:
	contexts []ModuleGraph
	files    map[string]WorkspaceFile
	local    SortedStrings
}

pub fn (g &WorkspaceGraph) membership(uri string) WorkspaceFile {
	return g.files[uri] or { WorkspaceFile{} }
}

pub fn (g &WorkspaceGraph) context(uri string) ?ModuleGraph {
	slot := g.membership(uri).context()?
	return g.contexts[slot]
}

pub fn (g &WorkspaceGraph) builds(uri string, scope ?Reachability) []ModuleSet {
	file := g.files[uri] or { return [] }
	contexts := if slot := file.context() {
		g.contexts[slot..slot + 1]
	} else {
		g.contexts
	}
	mut sets := []ModuleSet{cap: file.contexts}
	for context in contexts {
		modules := context.reachable(uri, scope) or { continue }
		sets << modules
	}
	return sets
}

pub fn (g &WorkspaceGraph) dependencies(uri string) ?ModuleSet {
	context := g.context(uri)?
	return context.reachable(uri, Reachability.dependencies)
}
