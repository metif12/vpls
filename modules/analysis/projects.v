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
	files.poll(0)!
	changes := files.store.changes(q.verified_at)
	if !changes.complete { return error('project inputs were released') }
	q.value.world = q.value.world.with_control(files.Control)
	if q.verified_at == changes.revision { return q.value }
	mut sources := []Source{}
	for id in changes {
		files.poll(0)!
		previous := q.value.world.input[Source](id) or { continue }
		view := files.store.view(id)!
		if voidptr(view.text) == voidptr(previous.view.text) { continue }
		sources << files.source(view)!
	}
	if sources.len > 0 {
		value := q.value.refresh(changes.revision, sources)!
		files.poll(0)!
		q.value = value
	}
	q.verified_at = changes.revision
	return q.value
}

fn (mut q ProjectQuery) retained_bytes(files &Files) uint {
	mut bytes := uint(0)
	if colors := q.value.file_colors {
		bytes = uint(colors.items.cap) * sizeof(ColorLiteral)
	}
	changes := files.store.changes(q.verified_at)
	if !changes.complete { return bytes + q.value.source_bytes() }
	mut current := true
	for id in changes {
		source := q.value.world.input[Source](id) or { continue }
		current = false
		if cached := files.files[id] {
			if cached.value.matches(source.view) { continue }
		}
		bytes += uint(source.view.text.content.len)
	}
	if current { q.verified_at = changes.revision }
	return bytes
}

@[heap]
struct DependencyScope {
	Membership = project.empty_membership
mut:
	file        ?FileId
	verified_at u64
	structure   u64
}

fn (s &DependencyScope) includes(store &vfs.Store, id FileId) !bool {
	if id in s.owners { return true }
	return s.admits(store.uri(id)!, .dependencies)
}

type ProjectEntry = storage.CacheEntry[ProjectMemo]

struct ProjectMemo {
	root  FileId
	scope &DependencyScope
	query ProjectQuery
}

fn (m &ProjectMemo) cache_cost() uint {
	world := m.query.value.world
	mut bytes := uint(world.file_ids().len) * sizeof(Source)
	for id in world.file_ids(m.root) {
		source := world.input[Source](id) or { continue }
		bytes += source.queries.syntax.tree.packed_bytes()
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
	active          ?&ProjectEntry
	resident        ?&ProjectEntry
	cache           &Cache[ProjectMemo] = &Cache[ProjectMemo]{}
pub mut:
	structure u64
}

fn (d &Projects) scope_for(id FileId) ?&DependencyScope {
	current := d.scope
	if file := current.file {
		if current.same_module(file, id) { return current }
	}
	if entry := d.projects[id] { return entry.value.scope }
	for root, entry in d.projects {
		scope := entry.value.scope
		if scope.same_module(root, id) { return scope }
	}
	return none
}

pub fn (mut d Projects) needs_discovery(input FileId) !bool {
	mut scope := d.scope_for(input) or { return true }
	d.scope = scope
	if scope.structure != d.structure { return true }
	file := scope.file or { return true }
	if file != input && !d.files.store.is_open(file) { return true }
	store := d.files.store
	changes := store.changes(scope.verified_at)
	if scope.verified_at == changes.revision { return false }
	owner := scope.owners[input] or { return true }
	memo := d.projects[owner.root] or { return true }
	if !changes.complete { return true }
	snapshot := memo.value.query.value
	for id in changes {
		changed := store.open_state_changed_since(id, scope.verified_at)
		if changed && scope.includes(store, id)! { return true }
		if id !in scope.owners { continue }
		source := snapshot.source(id) or { return true }
		current := store.view(id) or { return true }
		if !d.files.imports_unchanged(source, current)! { return true }
	}
	scope.verified_at = changes.revision
	return false
}

pub fn Projects.new(files &Files) &Projects {
	return &Projects{ files: files }
}

pub fn (mut d Projects) install(input Membership, file ?FileId) bool {
	changed := d.scope.Membership != input
	if changed { d.scope = &DependencyScope{ Membership: input } }
	if file != none {
		d.scope.file = file
		d.scope.verified_at = d.files.store.changes(0).revision
		d.scope.structure = d.structure
	}
	if changed && input.owners.len == 0 {
		d.prune(d.active)
		d.files.pin(d.owned_inputs())
	}
	return changed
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
	if owner := d.scope.owners[view.id] { root = owner.root }
	mut previous := d.active
	if mut entry := d.projects[root] {
		same := voidptr(entry.value.scope) == voidptr(d.scope)
		if same { return d.refresh(mut entry) }
		previous = entry
	}
	prior := if memo := previous { memo.value.query.value } else { none }
	inputs := if scope := d.scope.owners[view.id] {
		d.scope.groups[scope.context]
	} else {
		ModuleInputs([Module[FileId]{view.uri, [view.id]}])
	}
	query := d.files.capture(inputs, prior)!
	d.remove(root)
	memo := ProjectMemo{root, d.scope, query}
	mut entry := d.cache.insert(memo, .pinned)
	d.projects[root] = entry
	d.focus(mut entry)
	d.prune(d.active)
	d.files.pin(d.owned_inputs())
	return query.value
}

fn (mut d Projects) refresh(mut entry ProjectEntry) !&Project {
	mut query := &entry.value.query
	revision := query.value.revision
	value := query.refresh(mut d.files)!
	if value.revision != revision { entry.changed() }
	d.focus(mut entry)
	return value
}

fn (mut d Projects) focus(mut entry ProjectEntry) {
	d.active = &entry
	root := entry.value.root
	owner := d.resident
	if owner != none && owner.value.root == root { return }
	if owner != none && d.covers(owner.value, root) {
		entry.retain(.evictable)
		entry.touch()
		return
	}
	d.promote(mut entry)
}

fn (d &Projects) covers(memo &ProjectMemo, root FileId) bool {
	if memo.scope.structure != d.structure { return false }
	world := memo.query.value.world
	if !world.contains(root) { return false }
	return world.file_ids(memo.root).any(d.files.store.is_open(it))
}

fn (mut d Projects) promote(mut entry ProjectEntry) {
	if mut owner := d.resident { owner.retain(.evictable) }
	entry.retain(.pinned)
	d.resident = &entry
}

fn (mut d Projects) remove(key FileId) {
	mut entry := d.projects[key] or { return }
	active, resident := d.active, d.resident
	if active != none && active.value.root == key { d.active = none }
	if resident != none && resident.value.root == key { d.resident = none }
	entry.remove()
	d.projects.delete(key)
}

fn (mut f Files) capture(inputs ModuleInputs, base ?&Project) !ProjectQuery {
	value := f.snapshot(inputs, base)!
	return ProjectQuery{inputs, value, value.revision}
}

pub fn (mut f Files) snapshot(inputs ModuleInputs,
	previous ?&Project) !&Project {
	mut modules := []Module[Source]{cap: inputs.len}
	for group in inputs {
		sources := group.files.map(f.source(f.store.view(it)!)!)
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
	if mut active := d.active {
		if d.resident == none { d.promote(mut active) }
	}
	d.files.retain(d.owned_inputs())
}

fn (mut d Projects) prune(requested ?&ProjectEntry) {
	opened := d.files.store.open_files()
	target := if entry := requested { entry.value.root } else { none }
	mut retired := []FileId{}
	for root, entry in d.projects {
		if target == ?FileId(root) { continue }
		scope := entry.value.scope
		prior := target != none && scope.same_module(root, target)
		current := target != none && d.scope.same_module(root, target)
		keep := opened.any(scope.same_module(root, it))
		if prior || current || !keep { retired << root }
	}
	for key in retired { d.remove(key) }
}

fn (p &Projects) owned_inputs() map[FileId]bool {
	mut inputs := map[FileId]bool{}
	inputs.reserve(u32(p.scope.owners.len))
	mut retained := []bool{len: p.scope.groups.len}
	for root, entry in p.projects {
		memo := &entry.value
		memo.query.modules.retain(mut inputs)
		if voidptr(memo.scope) != voidptr(p.scope) { continue }
		scope := p.scope.owners[root] or { continue }
		retained[scope.context] = true
	}
	if query := p.workspace_query { query.modules.retain(mut inputs) }
	for id in p.files.store.open_files() {
		inputs[id] = true
		owner := p.scope.owners[id] or { continue }
		if retained[owner.context] { continue }
		p.scope.groups[owner.context].retain(mut inputs)
		retained[owner.context] = true
	}
	return inputs
}

pub fn (mut d Projects) workspace(inputs ModuleInputs,
	base ?&Project) !&Project {
	if mut query := d.workspace_query {
		if query.modules == inputs { return query.refresh(mut d.files) }
	}
	if mut entry := d.active {
		current := entry.value.query.modules
		if current == inputs { return d.refresh(mut entry) }
	}
	query := d.files.capture(inputs, base)!
	d.workspace_query = query
	d.files.pin(d.owned_inputs())
	return query.value
}

pub fn (mut p Projects) trim() []string {
	if p.cache.cost == 0 { return p.files.trim() }
	mut retained := uint(0)
	active, resident := p.active, p.resident
	for id, mut memo in p.projects {
		current := active != none && active.value.root == id
		pinned := resident != none && resident.value.root == id
		if current && pinned { continue }
		retained += memo.value.query.retained_bytes(p.files)
	}
	limit := p.files.parsing.limit
	total := p.cache.cost + retained
	if total <= limit { return p.files.trim() }
	mut candidate := p.cache.oldest_fitting(total - limit)
	for p.cache.cost + retained > limit {
		mut entry := candidate or { break }
		root := entry.value.root
		retained -= entry.value.query.retained_bytes(p.files)
		if active != none && active.value.root == root {
			p.promote(mut entry)
		} else {
			p.remove(root)
		}
		candidate = p.cache.oldest
	}
	p.files.pin(p.owned_inputs())
	return p.files.trim()
}
