module analysis

import modules.storage { Cache }
import modules.project { Membership, Module, ModuleInputs }
import modules.vfs { FileId, View }

struct ProjectQuery {
	modules ModuleInputs
mut:
	value       &Project
	verified_at u64
}

fn (mut q ProjectQuery) refresh(mut files Files) !&Project {
	changes := files.store.changes(q.verified_at)
	revision := changes.revision
	files.poll(0)!
	q.value.world = q.value.world.with_control(files.Control)
	if q.verified_at == revision {
		return q.value
	}
	mut sources := []Source{}
	if !changes.complete {
		return error('project inputs were released')
	}
	for id in changes {
		files.poll(0)!
		previous := q.value.source(id) or { continue }
		view := files.store.view(id)!
		if voidptr(view.text) == voidptr(previous.view.text) { continue }
		sources << files.source(view)!
	}
	if sources.len > 0 {
		value := q.value.refresh(revision, sources)!
		files.poll(0)!
		q.value = value
	}
	q.verified_at = revision
	return q.value
}

fn (q &ProjectQuery) retained_bytes(files &Files) uint {
	mut bytes := uint(q.value.file_colors.items.cap) * sizeof(ColorLiteral)
	changes := files.store.changes(q.verified_at)
	if !changes.complete {
		return bytes + q.value.source_bytes()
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

type ProjectEntry = storage.CacheEntry[ProjectMemo]

struct ProjectMemo {
	root  FileId
	scope &DependencyScope
	query ProjectQuery
}

fn (m &ProjectMemo) cache_cost() uint {
	world := m.query.value.world
	mut bytes := uint(1)
	for id in world.file_ids() {
		source := world.input[Source](id) or { continue }
		bytes += sizeof(Source) + source.queries.syntax.tree.packed_bytes()
	}
	return bytes
}

@[heap; noinit]
pub struct Projects {
	files &Files
mut:
	scope           &DependencyScope = &DependencyScope{}
	workspace_query ?ProjectQuery
	projects        map[FileId]&ProjectEntry
	active          FileId              = FileId(-1)
	resident        FileId              = FileId(-1)
	cache           &Cache[ProjectMemo] = &Cache[ProjectMemo]{}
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
	if scope.file != view.id && !d.files.store.is_open(scope.file) {
		return true
	}
	if scope.verified_at == view.revision { return false }
	owner := scope.owners[view.id] or { return true }
	memo := d.projects[owner.root] or { return true }
	changes := d.files.store.changes(scope.verified_at)
	if !changes.complete { return true }
	snapshot := memo.value.query.value
	for id in changes {
		member := id in scope.owners
		changed := d.files.store.open_state_changed_since(id, scope.verified_at)
		if changed {
			uri := d.files.store.uri(id)!
			if member || scope.admits(uri) { return true }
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
	d.files.poll(0)!
	mut root := view.id
	if scope := d.scope.owners[view.id] {
		root = scope.root
	}
	mut previous := d.cached(d.active)
	if mut entry := d.projects[root] {
		previous = entry.value.query.value
		if voidptr(entry.value.scope) == voidptr(d.scope) {
			mut query := &entry.value.query
			revision := query.value.revision
			value := query.refresh(mut d.files)!
			if value.revision != revision { entry.changed() }
			d.focus(mut entry)
			return value
		}
	}
	inputs := d.project_inputs(view)
	query := ProjectQuery.capture(inputs, previous, mut d.files)!
	d.remove(root)
	memo := ProjectMemo{root, d.scope, query}
	mut entry := d.cache.insert(memo, pinned: true)
	d.projects[root] = entry
	d.focus(mut entry)
	d.prune(root)
	d.files.pin(d.owned_inputs())
	return query.value
}

fn (mut d Projects) focus(mut entry ProjectEntry) {
	d.active = entry.value.root
	if d.resident == d.active { return }
	if d.resident_covers(d.active) {
		entry.pin(false)
		entry.touch()
		return
	}
	d.promote(mut entry)
}

fn (d &Projects) resident_covers(root FileId) bool {
	owner := d.projects[d.resident] or { return false }
	if owner.value.scope.structure != d.structure { return false }
	world := owner.value.query.value.world
	if !world.contains(root) { return false }
	return world.file_ids(d.resident).any(d.files.store.is_open(it))
}

fn (mut d Projects) promote(mut entry ProjectEntry) {
	if mut owner := d.projects[d.resident] { owner.pin(false) }
	entry.pin(true)
	d.resident = entry.value.root
}

fn (mut d Projects) remove(key FileId) {
	mut entry := d.projects[key] or { return }
	entry.remove()
	d.projects.delete(key)
}

fn (d &Projects) project_inputs(view View) ModuleInputs {
	scope := d.scope.owners[view.id] or {
		return [Module[FileId]{view.uri, [view.id]}]
	}
	return d.scope.modules[scope.start..scope.end]
}

fn ProjectQuery.capture(inputs ModuleInputs, previous ?&Project,
	mut files Files) !ProjectQuery {
	value := files.snapshot(inputs, previous)!
	return ProjectQuery{inputs, value, value.revision}
}

pub fn (mut f Files) snapshot(inputs ModuleInputs,
	previous ?&Project) !&Project {
	mut modules := []Module[Source]{cap: inputs.len}
	for group in inputs {
		mut sources := []Source{cap: group.files.len}
		for id in group.files {
			view := f.store.view(id)!
			sources << f.source(view)!
		}
		modules << Module[Source]{group.path, sources}
	}
	revision := f.store.changes(0).revision
	mut snapshot := Project.new(revision, modules, previous)!
	f.poll(0)!
	snapshot.world = snapshot.world.with_control(f.Control)
	return snapshot
}

pub fn (mut d Projects) retain_open() {
	if d.files.store.open_count() == 0 {
		d = Projects{ files: d.files, structure: d.structure }
		d.files.clear()
		return
	}
	d.workspace_query = none
	d.prune(none)
	if mut active := d.projects[d.active] {
		if d.resident !in d.projects { d.promote(mut active) }
	} else {
		d.active = FileId(-1)
	}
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
	if workspace := p.workspace_query {
		for id in workspace.value.world.file_ids() {
			inputs[id] = true
		}
	}
	mut groups := map[int]int{}
	for id in p.files.store.open_files() {
		inputs[id] = true
		scope := p.scope.owners[id] or { continue }
		groups[scope.start] = scope.end
	}
	for start, end in groups {
		for group in p.scope.modules[start..end] {
			for id in group.files { inputs[id] = true }
		}
	}
	return inputs
}

pub fn (mut d Projects) workspace(inputs ModuleInputs,
	base ?&Project) !&Project {
	if mut query := d.workspace_query {
		if query.modules == inputs { return query.refresh(mut d.files) }
	}
	mut reusable := ?ProjectQuery(none)
	if entry := d.projects[d.active] {
		if entry.value.query.modules == inputs { reusable = entry.value.query }
	}
	mut query := reusable or {
		ProjectQuery.capture(inputs, base, mut d.files)!
	}
	value := query.refresh(mut d.files)!
	d.workspace_query = query
	d.files.pin(d.owned_inputs())
	return value
}

pub fn (mut p Projects) trim() []string {
	if p.cache.cost == 0 { return p.files.trim() }
	mut retained := uint(0)
	for id, memo in p.projects {
		if id == p.active && id == p.resident { continue }
		retained += memo.value.query.retained_bytes(p.files)
	}
	limit := p.files.parsing.limit
	if p.cache.cost + retained <= limit { return p.files.trim() }
	for p.cache.cost + retained > limit {
		mut entry := p.cache.oldest or { break }
		root := entry.value.root
		retained -= entry.value.query.retained_bytes(p.files)
		if root == p.active {
			p.promote(mut entry)
		} else {
			p.remove(root)
		}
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
