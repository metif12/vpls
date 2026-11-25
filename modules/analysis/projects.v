module analysis

import modules.storage { Cache, CacheEntry }
import modules.project { Membership, Module, ModuleInputs, Workspace }
import modules.vfs { FileId, View }

struct ProjectQuery {
	modules ModuleInputs
mut:
	value       &Project
	verified_at u64
}

fn (mut q ProjectQuery) refresh(mut files Files, check_imports bool) !&Project {
	changes := files.store.changes(q.verified_at)
	revision := changes.revision
	files.check()!
	q.value.world = q.value.world.with_control(files.Control)
	if q.verified_at == revision {
		return q.value
	}
	mut sources := []Source{}
	if !changes.complete {
		return error('project inputs were released')
	}
	for id in changes {
		files.check()!
		previous := q.value.source(id) or { continue }
		view := files.store.view(id)!
		if voidptr(view.text) == voidptr(previous.view.text) { continue }
		if check_imports && !files.imports_unchanged(previous, view)! {
			return error('workspace imports changed')
		}
		sources << files.source(view)!
	}
	if sources.len > 0 {
		value := q.value.refresh(revision, sources)!
		files.check()!
		q.value = value
	}
	q.verified_at = revision
	return q.value
}

fn (q &ProjectQuery) retained_bytes(files &Files) uint {
	mut bytes := uint(0)
	changes := files.store.changes(q.verified_at)
	if !changes.complete {
		return q.value.source_bytes()
	}
	for id in changes {
		source := q.value.source(id) or { continue }
		size := uint(source.view.text.content.len)
		owner := files.files[id] or {
			bytes += size
			continue
		}
		if voidptr(owner.value.view.text) != voidptr(source.view.text) {
			bytes += size
		}
	}
	return bytes
}

@[heap]
struct DependencyScope {
	Membership = project.empty_membership
mut:
	file        FileId = FileId(-1)
	verified_at u64
	structure   u64
}

struct ProjectMemo {
	root  FileId
	scope &DependencyScope
	query ProjectQuery
}

fn (m &ProjectMemo) cache_cost() uint {
	return m.query.value.weight
}

struct CatalogRevision {
	inventory u64
	documents u64
}

@[heap; noinit]
pub struct Projects {
	files &Files
mut:
	scope      &DependencyScope = &DependencyScope{}
	workspaces []ProjectQuery
	catalog    ?CatalogRevision
	projects   map[FileId]&CacheEntry[ProjectMemo]
	active     FileId              = FileId(-1)
	cache      &Cache[ProjectMemo] = &Cache[ProjectMemo]{}
pub mut:
	structure u64
}

fn (d &Projects) scope_for(id FileId) ?&DependencyScope {
	current := d.scope
	if current.file >= 0 && current.same_module(current.file, id) {
		return current
	}
	if entry := d.projects[id] { return entry.value.scope }
	for root, entry in d.projects {
		if entry.value.scope.same_module(root, id) {
			return entry.value.scope
		}
	}
	return none
}

pub fn (mut d Projects) needs_discovery(view View) !bool {
	mut scope := d.scope_for(view.id) or { return true }
	if voidptr(scope) != voidptr(d.scope) {
		d.scope = scope
		d.files.pin(d.owned_inputs())
	}
	if scope.structure != d.structure { return true }
	if scope.verified_at == view.revision { return false }
	owner := scope.owners[view.id] or { return true }
	memo := d.projects[owner.root] or { return true }
	changes := d.files.store.changes(scope.verified_at)
	if !changes.complete { return true }
	snapshot := memo.value.query.value
	for id in changes {
		member := id in scope.owners
		changed := d.files.store.open_state_changed_since(id, scope.verified_at)
		if changed && (member || scope.contains_uri(d.files.store.uri(id)!)!) {
			return true
		}
		if !member { continue }
		source := snapshot.source(id) or { return true }
		current := d.files.store.view(id) or { return true }
		if !d.files.imports_unchanged(source, current)! { return true }
	}
	scope.verified_at = changes.revision
	return false
}

pub fn (mut d Projects) discovered(view View) {
	d.scope.file = view.id
	d.scope.verified_at = view.revision
	d.scope.structure = d.structure
}

pub fn Projects.new(files &Files) &Projects {
	return &Projects{ files: files }
}

pub fn (mut d Projects) install(membership Membership) bool {
	if d.scope.Membership == membership {
		return false
	}
	d.scope = &DependencyScope{ Membership: membership }
	if membership.owners.len == 0 {
		d.prune(FileId(-1))
	}
	d.files.pin(d.owned_inputs())
	return true
}

pub fn (d &Projects) modules() Membership {
	return d.scope.Membership
}

pub fn (p &Projects) cached(root FileId) ?&Project {
	memo := p.projects[root] or { return none }
	return memo.value.query.value
}

pub fn (mut d Projects) project(view View) !&Project {
	d.files.check()!
	mut root := view.id
	if scope := d.scope.owners[view.id] {
		root = scope.root
	}
	mut previous := d.cached(d.active)
	if d.active != root {
		if mut prior := d.projects[d.active] { prior.pin(false) }
	}
	d.active = root
	if mut entry := d.projects[root] {
		entry.pin(true)
		previous = entry.value.query.value
		if voidptr(entry.value.scope) == voidptr(d.scope) {
			mut query := &entry.value.query
			value := query.refresh(mut d.files, false)!
			entry.changed()
			return value
		}
	}
	inputs := d.project_inputs(view)
	mut query := d.assemble(inputs, previous)!
	query.value.owner = root
	d.remove(root)
	mut memo := d.cache.insert(ProjectMemo{root, d.scope, query})
	memo.pin(true)
	d.projects[root] = memo
	d.prune(root)
	d.files.pin(d.owned_inputs())
	return query.value
}

fn (mut d Projects) remove(key FileId) {
	mut memo := d.projects[key] or { return }
	memo.remove()
	d.projects.delete(key)
}

fn (d &Projects) project_inputs(view View) ModuleInputs {
	scope := d.scope.owners[view.id] or {
		return [Module[FileId]{view.uri, [view.id]}]
	}
	return d.scope.modules[scope.start..scope.end]
}

fn (mut d Projects) assemble(inputs ModuleInputs, previous ?&Project) !ProjectQuery {
	modules := inputs.map(d.materialize(it)!)
	revision := d.files.store.changes(0).revision
	mut value := Project.new(revision, modules, previous)!
	d.files.check()!
	value.world = value.world.with_control(d.files.Control)
	return ProjectQuery{inputs, value, revision}
}

fn (mut d Projects) materialize(group Module[FileId]) !Module[Source] {
	mut sources := []Source{cap: group.files.len}
	for id in group.files {
		view := d.files.store.view(id)!
		sources << d.files.source(view)!
	}
	return Module[Source]{group.path, sources}
}

pub fn (mut d Projects) close() {
	d.workspaces = []
	d.prune(none)
	if d.active !in d.projects { d.active = FileId(-1) }
	d.files.retain(d.owned_inputs())
}

fn (mut d Projects) prune(requested ?FileId) {
	opened := d.files.store.open_files()
	mut retired := []FileId{}
	for key, memo in d.projects {
		if d.retains(memo.value, requested, opened) { continue }
		retired << key
	}
	for key in retired { d.remove(key) }
}

fn (p &Projects) owned_inputs() map[FileId]bool {
	mut inputs := map[FileId]bool{}
	for _, memo in p.projects {
		snapshot := memo.value.query.value
		for id in snapshot.world.file_ids() { inputs[id] = true }
	}
	for workspace in p.workspaces {
		for id in workspace.value.world.file_ids() {
			inputs[id] = true
		}
	}
	mut scopes := map[int]bool{}
	for id in p.files.store.open_files() {
		inputs[id] = true
		scope := p.scope.owners[id] or { continue }
		for slot in scope.start .. scope.end { scopes[slot] = true }
	}
	for slot, _ in scopes {
		for id in p.scope.modules[slot].files { inputs[id] = true }
	}
	return inputs
}

pub fn (mut d Projects) read(workspaces []Workspace,
	previous &Project) ![]&Project {
	Workspace.install(mut d.files.store, ...workspaces)!
	mut queries := []ProjectQuery{cap: workspaces.len}
	mut snapshots := []&Project{cap: workspaces.len}
	for workspace in workspaces {
		query := d.capture(workspace, previous)!
		snapshots << query.value
		queries << query
	}
	d.files.check()!
	d.workspaces = queries
	d.catalog = none
	d.files.pin(d.owned_inputs())
	return snapshots
}

fn (mut d Projects) capture(workspace Workspace, previous &Project) !ProjectQuery {
	d.files.seed(workspace)!
	inputs := workspace.inputs(d.files.store)!
	mut query := d.cached_workspace(inputs) or { d.assemble(inputs, previous)! }
	query.refresh(mut d.files, false)!
	return query
}

pub fn (mut d Projects) workspace(file FileId, inventory u64) ?&Project {
	if d.workspaces.len != 1 { return none }
	mut query := &d.workspaces[0]
	revision := d.files.store.changes(0).revision
	if d.catalog? != CatalogRevision{inventory, revision} { return none }
	if !query.value.world.contains(file) { return none }
	return query.refresh(mut d.files, false) or { none }
}

pub fn (mut d Projects) catalog_project(groups []Workspace, base &Project,
	inventory u64) !&Project {
	workspace := Workspace.combine(groups)!
	if workspace.modules.len == 0 { return base }
	Workspace.install(mut d.files.store, workspace)!
	query := d.capture(workspace, base)!
	d.files.check()!
	snapshot := query.value
	retained := snapshot.source_bytes() + snapshot.weight
	if retained <= d.files.parsing.limit {
		d.workspaces = [query]
		d.catalog = CatalogRevision{inventory, query.verified_at}
	} else {
		if d.workspaces.len == 0 { return snapshot }
		d.workspaces = []
		d.catalog = none
	}
	d.files.pin(d.owned_inputs())
	return snapshot
}

fn (d &Projects) cached_workspace(inputs ModuleInputs) ?ProjectQuery {
	for query in d.workspaces {
		if query.modules == inputs { return query }
	}
	entry := d.projects[d.active] or { return none }
	query := entry.value.query
	return if query.modules == inputs { query } else { none }
}

pub fn (mut d Projects) workspace_snapshots() ![]&Project {
	mut snapshots := []&Project{cap: d.workspaces.len}
	for mut query in d.workspaces {
		snapshots << query.refresh(mut d.files, true)!
	}
	return snapshots
}

pub fn (d &Projects) workspace_contains(id FileId) bool {
	return d.workspaces.any(it.value.world.contains(id))
}

pub fn (mut p Projects) trim() []string {
	if p.cache.cost == 0 { return p.files.trim() }
	mut retained := uint(0)
	for id, memo in p.projects {
		if id == p.active { continue }
		retained += memo.value.query.retained_bytes(p.files)
	}
	limit := p.files.parsing.limit
	if p.cache.cost + retained <= limit { return p.files.trim() }
	for p.cache.cost + retained > limit {
		entry := p.cache.oldest or { break }
		retained -= entry.value.query.retained_bytes(p.files)
		root := entry.value.root
		if p.workspaces.any(it.value.owner == root) { p.workspaces = [] }
		p.remove(root)
	}
	p.files.pin(p.owned_inputs())
	return p.files.trim()
}

fn (d &Projects) retains(memo ProjectMemo, requested ?FileId, opened []FileId) bool {
	root := memo.root
	if target := requested {
		if target == root || root == d.active { return true }
		if memo.scope.same_module(root, target) { return false }
		if d.scope.same_module(root, target) { return false }
	}
	return opened.any(memo.scope.same_module(root, it))
}
