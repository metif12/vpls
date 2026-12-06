module host

import os
import rand
import modules.task { Control }
import modules.vfs { Store }

fn test_library_and_compiler_are_independent_capabilities() {
	folder := os.join_path(os.temp_dir(), 'vpls-layers-' + rand.uuid_v4())
	os.mkdir(folder, mode: 0o700)!
	defer { os.rmdir_all(folder) or {} }
	library := os.join_path_single(folder, 'library')
	builtin := os.join_path_single(library, 'builtin')
	modules := os.join_path_single(folder, 'modules')
	os.mkdir_all(builtin)!
	os.mkdir_all(os.join_path_single(modules, 'builtin'))!
	os.setenv('VMODULES', modules, true)
	for compiler in ['', @VEXE] {
		os.setenv('VPLS_VEXE', compiler, true)
		for root in ['', library] {
			os.setenv('VLIB', root, true)
			tools := Toolchain.system()!
			assert (tools.formatter != none) == (compiler != '')
			workspace := tools.workspace
			assert (workspace.implicit.len == 1) == (root != '')
			if root == '' { continue }
			assert workspace.implicit[0].path == os.real_path(builtin)
		}
	}
}

fn test_compiler_links_keep_the_selected_library_and_entry_point() {
	$if windows {
		return
	}
	folder := os.join_path(os.temp_dir(), 'vpls-links-' + rand.uuid_v4())
	os.mkdir(folder, mode: 0o700)!
	defer { os.rmdir_all(folder) or {} }
	installed := os.join_path(folder, 'installed', 'v')
	library := os.join_path(os.dir(installed), 'vlib')
	os.mkdir_all(library)!
	script := [
		'#!/bin/sh',
		r'test -z "${VEXE+x}" || exit 1',
		r'printf %s "$0" > "$4"',
	]
	os.write_file(installed, script.join('\n') + '\n')!
	os.chmod(installed, 0o700)!
	entry := os.join_path(folder, 'selected', 'v')
	selected := os.join_path(os.dir(entry), 'vlib')
	os.mkdir_all(selected)!
	os.symlink(installed, entry)!
	alias := os.join_path_single(folder, 'v')
	os.symlink(os.join_path('selected', 'v'), alias)!
	driver := Compiler.find(alias)?
	assert string(driver) == alias
	assert driver.library()? == selected
	os.rmdir(selected)!
	assert driver.library()? == library
	mut store := &Store{}
	id := store.open('untitled:driver', 1, 'module main\n')!
	assert driver.format(store.view(id)!, Control{})! == alias
}

fn test_library_search_stays_within_the_compiler_installation() {
	folder := os.join_path(os.temp_dir(), 'vpls-layout-' + rand.uuid_v4())
	os.mkdir(folder, mode: 0o700)!
	defer { os.rmdir_all(folder) or {} }
	packaged := os.join_path(folder, 'lib', 'vlib')
	checkout := os.join_path(folder, 'vlib')
	name := $if windows { 'v.exe' } $else { 'v' }
	bin := Compiler(os.join_path(folder, 'bin', name))
	tool := Compiler(os.join_path(folder, 'tools', name))
	os.mkdir_all(os.dir(bin))!
	os.mkdir_all(os.dir(tool))!
	os.write_file(bin, '')!
	os.write_file(tool, '')!
	os.mkdir_all(packaged)!
	assert bin.library()? == packaged
	other := Compiler(os.join_path(os.dir(bin), 'other'))
	os.write_file(other, '')!
	assert other.library() == none
	assert tool.library() == none
	os.mkdir_all(os.join_path_single(checkout, 'builtin'))!
	assert bin.library()? == checkout
	os.write_file(os.join_path_single(folder, 'v.mod'), 'Module {}')!
	assert tool.library()? == checkout
}
