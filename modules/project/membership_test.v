module project

import modules.vfs { Store }

fn test_membership_groups_share_inputs_without_overwriting_first_ownership() {
	mut store := &Store{}
	one := Module[string]{'main', ['file:///one.v']}
	two := Module[string]{'main', ['file:///two.v']}
	lib := Module[string]{'lib', ['file:///lib.v']}
	groups := [ModuleSet([one, lib]), ModuleSet([two, lib])]
	files := {
		'file:///one.v': CapturedFile{ disk: 'fn one() {}' }
		'file:///two.v': CapturedFile{ disk: 'fn two() {}' }
		'file:///lib.v': CapturedFile{ disk: 'pub struct Item {}' }
	}
	local := [two.files[0], one.files[0], two.files[0]]
	workspace := Workspace{ groups: groups, files: files, local: local }
	assert workspace.graph()!.local == [one.files[0], two.files[0]]
	membership := Membership.load(mut store, workspace)!
	a := store.id('file:///one.v')?
	b := store.id('file:///two.v')?
	shared := store.id('file:///lib.v')?
	assert membership.modules.len == 4
	assert membership.owners[a] == ModuleScope{a, 0, 2}
	assert membership.owners[b] == ModuleScope{b, 2, 4}
	assert membership.owners[shared] == ModuleScope{shared, 0, 2}
	assert Membership.load(mut store)! == empty_membership
}

fn test_membership_load_rejects_conflicting_and_invalid_text_atomically() {
	mut store := &Store{}
	uri := 'file:///lib.v'
	first := captured_workspace(uri, 'pub struct Item {}')
	Membership.load(mut store, first)!
	id := store.id(uri)?
	before := store.view(id)!
	second := captured_workspace(uri, 'struct Other {}')
	if _ := Membership.load(mut store, first, second) {
		assert false
	}
	assert store.view(id)! == before
	bad := [u8(0xff)].bytestr()
	invalid := captured_workspace(uri, bad)
	if _ := Membership.load(mut store, invalid) {
		assert false
	}
	assert store.view(id)! == before
	missing := 'file:///missing.v'
	store.open(missing, 1, '')!
	store.close(missing)!
	committed := store.view(id)!
	group := ModuleSet([Module[string]{'lib', [uri, missing]}])
	incomplete := Workspace{ groups: [group], files: second.files }
	if _ := Membership.load(mut store, incomplete) {
		assert false
	}
	assert store.view(id)! == committed
}

fn captured_workspace(uri string, disk string) Workspace {
	group := ModuleSet([Module[string]{'lib', [uri]}])
	file := CapturedFile{ disk: disk }
	files := {
		uri: file
	}
	return Workspace{ groups: [group], files: files }
}
