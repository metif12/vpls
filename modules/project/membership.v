module project

import modules.vfs { FileId, Store }

@[noinit]
pub struct ModuleScope {
pub:
	start int
	end   int
}

pub const empty_scope = ModuleScope{}

@[noinit]
pub struct Membership {
pub:
	modules []Module[FileId]       @[required]
	owners  map[FileId]ModuleScope @[required]
}

pub const empty_membership = Membership{
	modules: []
	owners:  map[FileId]ModuleScope{}
}

struct MembershipBuilder {
mut:
	modules []Module[FileId]
	owners  map[FileId]ModuleScope
}

pub fn Membership.new(namespaces ...[]Module[FileId]) !Membership {
	mut capacity := 0
	for modules in namespaces {
		capacity += modules.len
	}
	mut builder := MembershipBuilder{
		modules: []Module[FileId]{cap: capacity}
	}
	for modules in namespaces {
		builder.add(modules)!
	}
	return Membership{builder.modules, builder.owners}
}

fn (mut b MembershipBuilder) add(modules []Module[FileId]) ! {
	mut paths := map[string]bool{}
	mut files := map[FileId]bool{}
	start := b.modules.len
	for input in modules {
		input.register(mut paths, mut files)!
		b.modules << Module[FileId]{input.path, input.files.clone()}
	}
	b.include(start, files)
}

fn (mut b MembershipBuilder) load(workspace &Workspace, store &Store) ! {
	mut files := map[FileId]bool{}
	start := b.modules.len
	for input in workspace.modules {
		b.modules << input.registered(store, mut files)!
	}
	b.include(start, files)
}

fn (mut b MembershipBuilder) include(start int, files map[FileId]bool) {
	scope := ModuleScope{start, b.modules.len}
	for id, _ in files {
		if id in b.owners { continue }
		b.owners[id] = scope
	}
}
