module project

import modules.sequence { SortedStrings }
import modules.ast { ImportSummary }

pub struct Module[T] {
pub:
	path  ModulePath
	files []T
}

fn (group Module[T]) linked(active bool) Module[T] {
	path := group.path as ResolvedModule
	if active || !path.globals { return group }
	hidden := ResolvedModule{ ...path, globals: false }
	return Module[T]{hidden, group.files}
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
	conditions  BuildConditions
	globals     bool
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

type ModuleEdges = [][]int

pub struct ModuleImports {
mut:
	imports  ModuleEdges
	callers  ModuleEdges
	symbolic []int
pub:
	bindings []map[string]int
pub mut:
	providers []int
}

pub fn ModuleImports.new(size int) ModuleImports {
	return ModuleImports{
		imports: ModuleEdges{ len: size }
		callers: ModuleEdges{ len: size }
	}
}

pub fn (g &ModuleImports) linked(slot int) []int {
	if g.providers.len == 0 { return [] }
	mut modules := [slot]
	g.callers.visit(mut modules)
	active := g.imports.visit(mut modules)
	return g.providers.filter(active[it])
}

pub fn ModuleImports.from[T](modules []Module[T]) !ModuleImports {
	mut graph := ModuleImports.new(modules.len)
	graph.bindings = []map[string]int{cap: modules.len}
	mut paths := map[string]int{}
	for slot, group in modules {
		name := group.path.identity()
		if name == '' || name in paths {
			return error('module paths must be nonempty and unique')
		}
		paths[name] = slot
	}
	for slot, group in modules {
		path := group.path
		if path is string {
			graph.symbolic << slot
			graph.bindings << paths
			continue
		}
		resolved := path as ResolvedModule
		if resolved.globals { graph.providers << slot }
		names := resolved.bindings(paths)!
		graph.bindings << names
		for _, target in names { graph.connect(slot, target) }
	}
	return graph
}

pub fn (mut g ModuleImports) connect(from int, to int) {
	g.imports[from] << to
	g.callers[to] << from
}

type ModuleMask = []bool

fn (mut seen ModuleMask) enqueue(slots []int, mut queue []int) {
	for slot in slots {
		if seen[slot] { continue }
		seen[slot] = true
		queue << slot
	}
}

fn (edges ModuleEdges) visit(mut queue []int, extra ...int) ModuleMask {
	mut seen := ModuleMask{ len: edges.len }
	for root in queue { seen[root] = true }
	seen.enqueue(extra, mut queue)
	for cursor := 0; cursor < queue.len; cursor++ {
		seen.enqueue(edges[queue[cursor]], mut queue)
	}
	return seen
}

pub fn (g &ModuleImports) extend(mut queue []int, scope Reachability) {
	if queue.len == 0 { return }
	edges, seeds, all := if scope == .consumers {
		g.callers, g.symbolic, g.providers
	} else {
		g.imports, g.providers, g.symbolic
	}
	seen := edges.visit(mut queue, ...seeds)
	if all.any(seen[it]) { queue = []int{len: edges.len, init: index} }
}

pub type ModuleSet = []Module[string]

fn ModuleSet.coalesce(groups []ModuleSet) []ModuleSet {
	if groups.len < 2 { return groups }
	mut providers := map[string]int{}
	mut modules := map[string]Module[string]{}
	for group in groups {
		for input in group {
			path := input.path
			name := path.identity()
			if name in modules && modules[name] != input { return groups }
			if path is ResolvedModule && path.globals { providers[name]++ }
			modules[name] = input
		}
	}
	for _, count in providers {
		if count != groups.len { return groups }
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
	if required.len == g.modules.len { return g.modules }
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
