module server

import modules.project { Membership, Module, ModuleScope }
import modules.analysis { Project, Source }
import modules.hir { Registry }
import modules.rpc { Fault }
import modules.vfs { FileId, View }

struct ProjectInputs {
mut:
	modules    Membership = project.empty_membership
	registries map[FileId]Registry
	cached     ?&Project
	workspace  Membership  = project.empty_membership
	selected   ModuleScope = project.empty_scope
}

pub fn (mut s Session) set_modules(membership Membership) {
	mut p := &s.documents.semantics
	if p.modules == membership { return }
	for id, _ in p.registries {
		if id in membership.owners { continue }
		ProjectInputs.release(id, mut p.registries)
	}
	s.documents.tokens.clear()
	s.documents.symbols.clear()
	p.modules = membership
	p.cached = none
}

fn (p &ProjectInputs) current(view View, selected ModuleScope) ?&Project {
	cached := p.cached?
	if cached.revision != view.revision || p.selected != selected {
		return none
	}
	contains := selected != project.empty_scope || cached.source(view.id) != none
	return if contains { cached } else { none }
}

fn (mut d Documents) project(requested View) !&Project {
	selected := d.semantics.modules.owners[requested.id] or { project.empty_scope }
	if cached := d.semantics.current(requested, selected) {
		d.check_project(cached)!
		return cached
	}
	modules := if selected != project.empty_scope {
		d.semantics.modules.modules[selected.start..selected.end]
	} else {
		[Module[FileId]{requested.uri, [requested.id]}]
	}
	mut registries := d.semantics.registries.clone()
	mut inputs := []Module[Source]{cap: modules.len}
	for input in modules {
		inputs << d.module_sources(input, mut registries)!
	}
	snapshot := Project.new(requested.revision, inputs) or {
		return Fault{.content_modified, err.msg()}
	}
	d.semantics.registries = registries
	d.semantics.cached = snapshot
	d.semantics.selected = selected
	return snapshot
}

fn (d &Documents) check_project(snapshot &Project) ! {
	for uri, _ in d.lost {
		id := d.store.id(uri) or { continue }
		if snapshot.source(id) == none {
			continue
		}
		return d.synchronized(uri)
	}
}

fn (mut d Documents) module_sources(input Module[FileId],
	mut registries map[FileId]Registry) !Module[Source] {
	mut sources := []Source{cap: input.files.len}
	for id in input.files {
		view := d.project_view(id)!
		sources << d.type_source(view, mut registries)!
	}
	return Module[Source]{input.path, sources}
}

fn (d &Documents) project_view(id FileId) !View {
	view := d.store.view(id) or {
		return Fault{.content_modified, err.msg()}
	}
	d.synchronized(view.uri)!
	return view
}

fn (mut d Documents) type_source(view View,
	mut registries map[FileId]Registry) !Source {
	cached := if snapshot := d.semantics.cached {
		snapshot.source(view.id)
	} else {
		none
	}
	reused := if previous := cached { previous.reuse(view) } else { none }
	if source := reused {
		return source
	}
	analyzed := d.analyze(view)!
	mut registry := if previous := registries[view.id] {
		previous
	} else {
		Registry.new(view.id)
	}
	source := analyzed.file.source(view, mut registry)!
	registries[view.id] = registry
	return source
}

fn (mut d Documents) close_analysis(id FileId) {
	d.forget(id)
	d.semantics.cached = none
	d.store.view(id) or {
		ProjectInputs.release(id, mut d.semantics.registries)
	}
}

fn ProjectInputs.release(id FileId, mut registries map[FileId]Registry) {
	if previous := registries[id] {
		mut registry := previous
		registry.clear()
		registries[id] = registry
	}
}
