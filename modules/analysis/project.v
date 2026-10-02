module analysis

import modules.hir { Index, Registry, Span, FileSource }
import modules.project { Module }
import modules.resolve { BodyBindings, DefinitionLink, World }
import modules.text { Encoding, Range }
import modules.vfs { FileId, View }

@[noinit]
pub struct Source {
	semantics FileSource @[required]
pub:
	view View @[required]
}

pub fn (f &File) source(view View, mut registry Registry) !Source {
	same_text := voidptr(f.text) == voidptr(view.text)
	if registry.file != view.id || !same_text {
		return error('source inputs belong to different snapshots')
	}
	semantics := registry.source(f.syntax.tree)!
	return Source{semantics, view}
}

pub fn (s &Source) reuse(view View) ?Source {
	same_text := voidptr(view.text) == voidptr(s.view.text)
	if view.id != s.view.id || !same_text {
		return none
	}
	return Source{s.semantics, view}
}

struct ProjectSource {
	source Source
	bodies BodyBindings
}

@[heap; noinit]
pub struct Project {
	files map[FileId]ProjectSource
	world &World
pub:
	revision u64
}

pub fn Project.new[T](revision u64, modules []Module[T]) !&Project {
	$if T !is Source {
		$compile_error('expected analyzed project sources')
	}
	mut files := map[FileId]Source{}
	mut inputs := []resolve.ModuleInput{cap: modules.len}
	for module_input in modules {
		inputs << Project.input(module_input, revision, mut files)!
	}
	world := World.new(inputs)!
	mut bound := map[FileId]ProjectSource{}
	for id, source in files {
		bodies := world.bind_bodies(source.semantics)!
		bound[id] = ProjectSource{source, bodies}
	}
	return &Project{bound, world, revision}
}

fn Project.input[T](m Module[T], revision u64,
	mut files map[FileId]Source) !resolve.ModuleInput {
	mut indexes := []&Index{cap: m.files.len}
	for source in m.files {
		indexes << source.register(revision, mut files)!
	}
	return resolve.ModuleInput{m.path, indexes}
}

fn (s Source) register(revision u64, mut files map[FileId]Source) !&Index {
	if revision != s.view.revision {
		return error('project inputs belong to different revisions')
	}
	id := s.view.id
	if id in files {
		return error('a source may belong to only one module')
	}
	files[id] = s
	return s.semantics.index
}

pub fn (p &Project) source(file FileId) ?Source {
	if source := p.files[file] {
		return source.source
	}
	return none
}

pub fn (p &Project) definition(file FileId, offset int) ?DefinitionLink {
	source := p.files[file] or { return none }
	if bindings := p.world.bind_at(source.source.semantics, offset) {
		return bindings.definition_at(offset)
	}
	return source.bodies.definition_at(offset)
}

pub fn (s &Source) range(span Span, encoding Encoding) !Range {
	if span.start > span.end {
		return error('reversed source range')
	}
	start := s.view.text.position(span.start, encoding)!
	end := s.view.text.position(span.end, encoding)!
	return Range{start, end}
}
