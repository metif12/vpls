module project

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
	targets []Directory
}

pub type ModulePath = ResolvedModule | string

pub fn (p ModulePath) identity() string {
	return match p {
		string { p }
		ResolvedModule { p.base }
	}
}

pub fn (p ModulePath) bind(modules map[string]int) !map[string]int {
	if p is string {
		return modules
	}
	resolved := p as ResolvedModule
	mut bindings := map[string]int{}
	for target in resolved.targets {
		id := modules[target.path] or {
			return error('unknown import target: ${target.path}')
		}
		bindings[target.module_path] = id
	}
	return bindings
}

type Edges = [][]int

fn (edges Edges) extend(mut queue []int) {
	mut reached := []bool{len: edges.len}
	for root in queue { reached[root] = true }
	for cursor := 0; cursor < queue.len; cursor++ {
		neighbors := edges[queue[cursor]]
		for target in neighbors {
			if reached[target] { continue }
			reached[target] = true
			queue << target
		}
	}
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
	mut paths := map[string]int{}
	mut owners := map[string]int{}
	for slot, group in modules {
		paths[group.path.identity()] = slot
		for uri in group.files { owners[uri] = slot }
	}
	mut imports := Edges{ len: modules.len }
	mut callers := Edges{ len: modules.len }
	for slot, group in modules {
		for _, target in group.path.bind(paths)! {
			imports[slot] << target
			callers[target] << slot
		}
	}
	return ModuleGraph{owners, imports, callers, modules}
}

pub struct ModuleGraph {
	owners  map[string]int
	imports Edges
	callers Edges
pub:
	modules ModuleSet
}

pub enum Reachability {
	dependencies
	consumers
}

pub fn (g &ModuleGraph) reachable(uri string, scope Reachability) ?ModuleSet {
	slot := g.owners[uri] or { return none }
	mut required := [slot]
	if scope == .consumers { g.callers.extend(mut required) }
	g.imports.extend(mut required)
	required.sort()
	return required.map(g.modules[it])
}

pub struct WorkspaceGraph {
	SourceSelection
pub:
	contexts []ModuleGraph
	headers  map[string]&ImportSummary
	local    []string
}

pub fn (g &WorkspaceGraph) context(uri string) ?ModuleGraph {
	mut selected := ?ModuleGraph(none)
	for context in g.contexts {
		if uri !in context.owners { continue }
		if selected != none { return none }
		selected = context
	}
	return selected
}

pub fn (g &WorkspaceGraph) dependencies(uri string) ?ModuleSet {
	context := g.context(uri)?
	return context.reachable(uri, .dependencies)
}
