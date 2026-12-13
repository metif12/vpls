module project

import modules.sequence { SortedStrings }
import modules.ast { ImportSummary }

pub struct Module[T] {
pub:
	path  ModulePath
	files []T
}

fn (group Module[T]) linked(active bool) Module[T] {
	path := group.path as &ResolvedModule
	if active || !path.globals { return group }
	hidden := &ResolvedModule{ ...path, globals: false }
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

pub type ModulePath = &ResolvedModule | string

pub fn (p ModulePath) == (other ModulePath) bool {
	if p is string { return other is string && p == other }
	if other is string { return false }
	first := p as &ResolvedModule
	second := other as &ResolvedModule
	return voidptr(first) == voidptr(second) || *first == *second
}

pub fn (p ModulePath) identity() string {
	return match p {
		string { p }
		&ResolvedModule { p.base }
	}
}

fn (p &ResolvedModule) target(path string) ?string {
	for index := p.targets.len - 1; index >= 0; index-- {
		edge := p.targets[index]
		if edge.module_path == path { return edge.path }
	}
	return none
}

fn (p &ResolvedModule) bindings(modules map[string]int) !map[string]int {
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
		resolved := path as &ResolvedModule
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
			path := input.path as &ResolvedModule
			name := path.base
			if name in modules && modules[name] != input { return groups }
			modules[name] = input
			if path.globals { providers[name]++ }
		}
	}
	for _, count in providers {
		if count != groups.len { return groups }
	}
	return [ModuleSet(modules.values())]
}

pub enum Reachability {
	dependencies
	consumers
}

pub struct ModuleContext {
	modules ModuleSet
	slot    int
}

pub fn (c ModuleContext) import_uri(path string) ?string {
	caller := c.modules[c.slot].path
	target := if caller is &ResolvedModule {
		caller.target(path)?
	} else {
		path
	}
	for group in c.modules {
		if group.path.identity() != target { continue }
		return group.files[0] or { none }
	}
	return none
}

fn (c ModuleContext) reachable(scope ?Reachability) !ModuleSet {
	direction := scope or { return c.modules }
	imports := ModuleImports.from(c.modules)!
	mut required := [c.slot]
	if direction == .consumers { imports.extend(mut required, direction) }
	if required.len == c.modules.len { return c.modules }
	imports.extend(mut required, .dependencies)
	required.sort()
	return required.map(c.modules[it])
}

struct ModuleSlot {
	context int
	index   int
}

pub struct WorkspaceFile {
pub:
	imports &ImportSummary = ast.no_imports
	slots   []ModuleSlot
}

pub fn (f WorkspaceFile) context() ?int {
	return if f.slots.len == 1 { f.slots[0].context } else { none }
}

pub struct WorkspaceGraph {
	SourceSelection
pub:
	contexts []ModuleSet
	files    map[string]WorkspaceFile
	local    SortedStrings
}

pub fn (g &WorkspaceGraph) membership(uri string) WorkspaceFile {
	return g.files[uri] or { WorkspaceFile{} }
}

pub fn (g &WorkspaceGraph) context(uri string) ?ModuleContext {
	file := g.files[uri] or { return none }
	modules := g.contexts[file.context()?]
	return ModuleContext{modules, file.slots[0].index}
}

pub type Builds = []ModuleSet

pub fn (g &WorkspaceGraph) builds(uri string, via ?Reachability) !Builds {
	file := g.files[uri] or { return [] }
	mut sets := Builds{ cap: file.slots.len }
	for slot in file.slots {
		modules := g.contexts[slot.context]
		context := ModuleContext{modules, slot.index}
		sets << context.reachable(via)!
	}
	return sets
}

pub fn (g &WorkspaceGraph) dependencies(uri string) ?ModuleSet {
	context := g.context(uri)?
	return context.reachable(Reachability.dependencies) or { none }
}
