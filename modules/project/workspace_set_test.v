module project

import modules.testkit.io { Memory }
import modules.vfs { FileId, Store }

fn test_workspace_set_owns_its_group_order_and_rejects_conflicting_text() {
	mut fs := Memory{
		directories: {
			'/lib': ['item.v']
		}
		contents:    {
			'/lib/item.v': 'pub struct First {}'
		}
	}
	config := BuildConfig.new(.linux, .amd64)
	input := Directory{'lib', '/lib'}
	first := Workspace.read(fs, config, [input])!
	fs.contents['/lib/item.v'] = 'pub struct Second {}'
	second := Workspace.read(fs, config, [input])!
	mut roots := [first]
	captured := WorkspaceSet.new(...roots)!
	roots[0] = second
	mut store := Store.new()
	installed := captured.install(mut store, empty_membership)!
	id := store.id('file:///lib/item.v')?
	assert store.view(id)!.text.content == 'pub struct First {}'
	if _ := WorkspaceSet.new(first, second) {
		assert false
	}
	assert store.view(id)!.text.content == 'pub struct First {}'
	empty := WorkspaceSet.new()!
	cleared := empty.install(mut store, installed)!
	assert cleared.modules.len == 0
	assert cleared.owners.len == 0
	if _ := store.view(id) {
		assert false
	}
}

fn test_membership_stores_validated_scopes_in_one_module_table() {
	mut files := [FileId(1)]
	shared := Module[FileId]{'lib', [FileId(3)]}
	first := [Module[FileId]{'main', files}, shared]
	second := [Module[FileId]{'main', [FileId(2)]}, shared]
	membership := Membership.new(first, second)!
	files.clear()
	assert membership.modules.len == 4
	assert membership.modules[0].files == [FileId(1)]
	left := membership.owners[FileId(1)]
	right := membership.owners[FileId(2)]
	assert left == ModuleScope{0, 2}
	assert right == ModuleScope{2, 4}
	assert membership.owners[FileId(3)] == left
	for _, scope in membership.owners {
		assert scope.start >= 0
		assert scope.start < scope.end
		assert scope.end <= membership.modules.len
	}
	assert Membership.new([]Module[FileId]{})! == empty_membership
}
