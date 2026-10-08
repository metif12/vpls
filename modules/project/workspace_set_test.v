module project

import modules.testkit.io { Memory }
import modules.vfs { Store }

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
	assert cleared.groups.len == 0
	assert cleared.owners.len == 0
	if _ := store.view(id) {
		assert false
	}
}
