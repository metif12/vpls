module analysis

import modules.hir { Index }
import modules.project { Module }
import modules.resolve { ModuleInput, World }
import modules.vfs { FileId }

@[heap; noinit]
pub struct Project {
	world &World
	files map[FileId]Source
mut:
	bound       ?&BoundSource
	occurrences ?ReferenceMemo
pub:
	revision u64
}

pub fn (p &Project) source(file FileId) ?Source {
	if source := p.files[file] {
		return source
	}
	return none
}

pub fn Project.new[T](revision u64, modules []Module[T]) !&Project {
	$if T !is Source {
		$compile_error('expected analyzed project sources')
	}
	files, inputs := Project.inputs(revision, modules)!
	world := World.new(inputs)!
	return &Project{ world: world, files: files, revision: revision }
}

pub fn (p &Project) revise[T](revision u64, modules []Module[T]) !&Project {
	$if T !is Source {
		$compile_error('expected analyzed project sources')
	}
	files, inputs := Project.inputs(revision, modules)!
	world := p.world.revise(inputs)!
	mut next := &Project{
		...p
		world:       world
		files:       files
		revision:    revision
		occurrences: none
	}
	next.release_closed()
	return next
}

fn Project.inputs(revision u64,
	modules []Module[Source]) !(map[FileId]Source, []ModuleInput) {
	mut count := 0
	for input in modules {
		count += input.files.len
	}
	mut files := map[FileId]Source{}
	files.reserve(u32(count))
	mut inputs := []ModuleInput{cap: modules.len}
	for module_input in modules {
		inputs << Project.input(module_input, revision, mut files)!
	}
	return files, inputs
}

fn Project.input(m Module[Source], revision u64,
	mut files map[FileId]Source) !ModuleInput {
	mut indexes := []&Index{cap: m.files.len}
	for source in m.files {
		if revision != source.view.revision {
			return error('mixed revisions')
		}
		id := source.view.id
		if id in files {
			return error('duplicate project source')
		}
		files[id] = source
		indexes << source.index
	}
	return ModuleInput{m.path, indexes}
}
