module project

import modules.vfs { Store }

fn test_membership_groups_share_inputs_without_overwriting_first_ownership() {
	mut store := &Store{}
	one := captured_module('main', 'file:///one.v', 'fn one() {}')
	two := captured_module('main', 'file:///two.v', 'fn two() {}')
	lib := captured_module('lib', 'file:///lib.v', 'pub struct Item {}')
	first := Workspace{[one, lib]}
	second := Workspace{[two, lib]}
	membership := Membership.load(mut store, first, second)!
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
	first := Workspace{[captured_module('lib', uri, 'pub struct Item {}')]}
	Membership.load(mut store, first)!
	id := store.id(uri)?
	before := store.view(id)!
	second := Workspace{[captured_module('lib', uri, 'struct Other {}')]}
	if _ := Membership.load(mut store, first, second) {
		assert false
	}
	assert store.view(id)! == before
	bad := [u8(0xff)].bytestr()
	invalid := Workspace{[captured_module('lib', uri, bad)]}
	if _ := Membership.load(mut store, invalid) {
		assert false
	}
	assert store.view(id)! == before
}

fn captured_module(name string, uri string, disk string) Module[&CapturedFile] {
	file := &CapturedFile{ uri: uri, disk: disk }
	return Module[&CapturedFile]{name, [file]}
}
