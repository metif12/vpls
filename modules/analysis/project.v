module analysis

import modules.hir { Index, Registry, Span, TypeSource }
import modules.resolve { DefinitionLink, ModuleInput, World }
import modules.text { Encoding, Range }
import modules.vfs { FileId, View }

pub struct Module[T] {
pub:
	path  string
	files []T
}

@[noinit]
pub struct Source {
	view  View       @[required]
	types TypeSource @[required]
}

pub fn (f &File) source(view View, mut registry Registry) !Source {
	same_text := voidptr(f.text) == voidptr(view.text)
	if registry.file != view.id || !same_text {
		return error('source inputs belong to different snapshots')
	}
	return Source{view, registry.types(f.syntax.tree)!}
}

pub fn (s Source) document() View {
	return s.view
}

pub fn (s &Source) reuse(view View) ?Source {
	same_text := voidptr(view.text) == voidptr(s.view.text)
	if view.id != s.view.id || !same_text {
		return none
	}
	return Source{view, s.types}
}

@[heap; noinit]
pub struct Project {
	files map[FileId]Source
	world &World
pub:
	revision u64
}

pub fn Project.new[T](revision u64, modules []Module[T]) !&Project {
	$if T !is Source {
		$compile_error('expected analyzed project sources')
	}
	mut files := map[FileId]Source{}
	mut inputs := []ModuleInput{cap: modules.len}
	for module_input in modules {
		inputs << module_input.input(revision, mut files)!
	}
	world := World.new(inputs)!
	return &Project{files, world, revision}
}

fn (m Module[T]) input(revision u64,
	mut files map[FileId]Source) !ModuleInput {
	mut indexes := []&Index{cap: m.files.len}
	for source in m.files {
		indexes << source.register(revision, mut files)!
	}
	return ModuleInput{m.path, indexes}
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
	return s.types.index
}

pub fn (p &Project) source(file FileId) ?Source {
	if source := p.files[file] {
		return source
	}
	return none
}

pub fn (p &Project) definition(file FileId, offset int) ?DefinitionLink {
	source := p.source(file)?
	bindings := p.world.bind_at(source.types, offset)?
	return bindings.definition_at(offset)
}

pub fn (s &Source) range(span Span, encoding Encoding) !Range {
	if span.start > span.end {
		return error('reversed source range')
	}
	start := s.view.text.position(span.start, encoding)!
	end := s.view.text.position(span.end, encoding)!
	return Range{start, end}
}
