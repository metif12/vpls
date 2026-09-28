module server

import modules.analysis { Module, Project, Source }
import modules.hir { Registry }
import modules.rpc { Fault }
import modules.vfs { FileId, View }

struct ProjectInputs {
mut:
	modules    []Module[FileId]
	registries map[FileId]Registry
	cached     ?&Project
}

pub fn (mut s Session) set_modules[T](modules []Module[T]) ! {
	$if T !is FileId {
		$compile_error('expected module FileId inputs')
	}
	mut paths := map[string]bool{}
	mut owners := map[FileId]bool{}
	mut owned := []Module[FileId]{cap: modules.len}
	for input in modules {
		ProjectInputs.register(input, mut paths, mut owners)!
		owned << Module[FileId]{input.path, input.files.clone()}
	}
	mut inputs := &s.documents.semantics
	for id, _ in inputs.registries {
		if id in owners {
			continue
		}
		ProjectInputs.release(id, mut inputs.registries)
	}
	inputs.modules = owned
	inputs.cached = none
}

fn ProjectInputs.register[T](input Module[T],
	mut paths map[string]bool, mut owners map[FileId]bool) ! {
	if input.path.len == 0 || input.path in paths {
		return error('module paths must be nonempty and unique')
	}
	paths[input.path] = true
	for id in input.files {
		if id !in owners {
			owners[id] = true
			continue
		}
		return error('a file may belong to only one module')
	}
}

fn (p &ProjectInputs) current(view View) ?&Project {
	cached := p.cached?
	if cached.revision != view.revision {
		return none
	}
	contains := p.modules.len > 0 || cached.source(view.id) != none
	return if contains { cached } else { none }
}

fn (mut d Documents) type_project(requested View) !&Project {
	if cached := d.semantics.current(requested) {
		d.check_project(cached)!
		return cached
	}
	modules := if d.semantics.modules.len > 0 {
		d.semantics.modules
	} else {
		[Module[FileId]{requested.uri, [requested.id]}]
	}
	mut registries := d.semantics.registries.clone()
	mut inputs := []Module[Source]{cap: modules.len}
	for input in modules {
		inputs << d.module_sources(input, mut registries)!
	}
	project := Project.new(requested.revision, inputs) or {
		return Fault{.content_modified, err.msg()}
	}
	d.semantics.registries = registries
	d.semantics.cached = project
	return project
}

fn (d &Documents) check_project(project &Project) ! {
	for uri, _ in d.lost {
		id := d.store.id(uri) or { continue }
		if project.source(id) == none {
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
	cached := if project := d.semantics.cached {
		project.source(view.id)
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
