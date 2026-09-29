module project

import modules.vfs { FileId }

@[noinit]
pub struct Membership {
pub:
	owners  map[FileId]bool  @[required]
	modules []Module[FileId] @[required]
}

pub fn Membership.new[T](modules []Module[T]) !Membership {
	$if T !is FileId {
		$compile_error('expected module FileId inputs')
	}
	mut paths := map[string]bool{}
	mut owners := map[FileId]bool{}
	mut owned := []Module[FileId]{cap: modules.len}
	for input in modules {
		Membership.register(input, mut paths, mut owners)!
		owned << Module[FileId]{input.path, input.files.clone()}
	}
	return Membership{owners, owned}
}

fn Membership.register[T](input Module[T],
	mut paths map[string]bool, mut owners map[FileId]bool) ! {
	if input.path.len == 0 || input.path in paths {
		return error('module paths must be nonempty and unique')
	}
	paths[input.path] = true
	before := owners.len
	for id in input.files {
		owners[id] = true
	}
	if owners.len - before != input.files.len {
		return error('a file may belong to only one module')
	}
}
