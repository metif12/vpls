module project

import modules.vfs { FileId, Store }

@[noinit]
pub struct ModuleGroup {
pub:
	modules []Module[FileId] @[required]
}

@[noinit]
pub struct Membership {
pub:
	groups []ModuleGroup  @[required]
	owners map[FileId]int @[required]
}

pub const empty_membership = Membership{
	groups: []
	owners: map[FileId]int{}
}

struct MembershipBuilder {
mut:
	groups []ModuleGroup
	owners map[FileId]int
}

pub fn Membership.new(groups ...[]Module[FileId]) !Membership {
	mut builder := MembershipBuilder{
		groups: []ModuleGroup{cap: groups.len}
	}
	for group in groups {
		builder.add(group)!
	}
	return Membership{builder.groups, builder.owners}
}

fn (mut b MembershipBuilder) add(modules []Module[FileId]) ! {
	mut paths := map[string]bool{}
	mut files := map[FileId]bool{}
	mut owned := []Module[FileId]{cap: modules.len}
	for input in modules {
		input.register(mut paths, mut files)!
		owned << Module[FileId]{input.path, input.files.clone()}
	}
	b.include(owned, files)
}

fn (mut b MembershipBuilder) load(workspace &Workspace, store &Store) ! {
	mut files := map[FileId]bool{}
	mut modules := []Module[FileId]{cap: workspace.modules.len}
	for input in workspace.modules {
		modules << input.registered(store, mut files)!
	}
	b.include(modules, files)
}

fn (mut b MembershipBuilder) include(modules []Module[FileId],
	files map[FileId]bool) {
	index := b.groups.len
	for id, _ in files {
		if id in b.owners { continue }
		b.owners[id] = index
	}
	b.groups << ModuleGroup{modules}
}

fn (m Module[T]) register(mut paths map[string]bool,
	mut files map[FileId]bool) ! {
	if m.path.len == 0 || m.path in paths {
		return error('module paths must be nonempty and unique')
	}
	paths[m.path] = true
	before := files.len
	for id in m.files {
		files[id] = true
	}
	if files.len - before != m.files.len {
		return error('a file may belong to only one module')
	}
}

fn (m Module[T]) registered(store &Store,
	mut files map[FileId]bool) !Module[FileId] {
	$if T !is string {
		$compile_error('expected module URI inputs')
	}
	mut ids := []FileId{len: m.files.len}
	for index, uri in m.files {
		id := store.id(uri) or { return error('workspace not installed') }
		ids[index] = id
		files[id] = true
	}
	return Module[FileId]{m.path, ids}
}
