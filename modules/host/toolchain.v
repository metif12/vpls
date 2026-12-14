module host

import modules.task.process
import modules.task { Control }
import modules.formatting { DocumentFormatter, Document }
import modules.project { BuildConfig, Directory, Discovery, Disk }
import os
import rand
import strings

type Compiler = string

fn Compiler.find(name string) ?Compiler {
	entry := os.expand_tilde_to_home(name)
	path := os.find_abs_path_of_executable(entry) or { return none }
	if !os.is_file(path) || !os.is_executable(path) { return none }
	return Compiler(path)
}

fn (v Compiler) library() ?Library {
	mut path := string(v)
	mut links := map[string]bool{}
	for os.is_link(path) {
		dir := os.real_path(os.dir(path))
		if local := Library.at(dir) { return local }
		if path in links { return none }
		links[path] = true
		path = os.readlink(path) or { break }
		if !os.is_abs_path(path) { path = os.join_path_single(dir, path) }
	}
	return Library.installed(os.real_path(path))
}

pub fn (v Compiler) format(document Document, control Control) !string {
	source := document.content
	if source.len == 0 { return source }
	local := Document.path(document.uri) or { return source }
	control.poll(0)!
	folder := os.join_path(os.temp_dir(), 'vpls-fmt-' + rand.uuid_v4())
	os.mkdir(folder, mode: 0o700)!
	defer { os.rmdir_all(folder) or {} }
	script := local.ends_with('.vsh')
	name := if script { os.file_name(local) } else { 'source.v' }
	path := os.join_path_single(folder, name)
	os.write_file(path, source)!
	mut environment := os.environ()
	environment.delete('VEXE')
	environment['VTMP'] = folder
	mut args := ['fmt', '-no-migrate-json2']
	if script { args << path }
	command := process.Command{
		program:     v
		args:        args
		environment: environment
		stdin_path:  if script { none } else { path }
	}
	mut output := strings.new_builder(source.len)
	command.run(control, output.write_string)!
	return output.str()
}

type Library = string

fn Library.at(root string) ?Library {
	path := os.join_path_single(root, 'vlib')
	if !os.is_dir(path) { return none }
	return Library(path)
}

fn Library.packaged(driver string) ?Library {
	dir := os.dir(driver)
	if os.file_name(dir) != 'bin' { return none }
	name := $if windows { 'v.exe' } $else { 'v' }
	entry := os.join_path_single(dir, name)
	if driver != entry && os.is_file(entry) {
		same := os.same_file(driver, entry) or { false }
		if !same { return none }
	}
	prefix := os.dir(dir)
	if checkout := Library.at(prefix) { return checkout }
	return Library.at(os.join_path_single(prefix, 'lib'))
}

fn Library.installed(driver string) ?Library {
	dir := os.dir(driver)
	if local := Library.at(dir) { return local }
	if packaged := Library.packaged(driver) { return packaged }
	mut root := dir
	for root != '' {
		if os.is_file(os.join_path_single(root, 'v.mod')) {
			lib := Library.at(root)?
			if os.is_dir(os.join_path_single(lib, 'builtin')) { return lib }
			return none
		}
		if os.exists(os.join_path_single(root, '.v.mod.stop')) { break }
		root = os.parent_dir(root)
	}
	return none
}

fn Library.select(compiler ?Compiler, override ?string) ?Library {
	if path := override {
		root := os.expand_tilde_to_home(path)
		if root == '' || !os.is_dir(root) { return none }
		return Library(root)
	}
	driver := compiler?
	return driver.library()
}

@[noinit]
pub struct Toolchain {
pub:
	workspace Discovery
	formatter ?DocumentFormatter
}

pub fn Toolchain.system() !Toolchain {
	name := os.getenv_opt('VPLS_VEXE') or { 'v' }
	compiler := Compiler.find(name)
	library := Library.select(compiler, os.getenv_opt('VLIB'))
	workspace := Toolchain.workspace(library)!
	formatter := if v := compiler { DocumentFormatter(v) } else { none }
	return Toolchain{workspace, formatter}
}

fn Toolchain.workspace(selected ?Library) !Discovery {
	config := BuildConfig.from_platform(os.user_os(), os.uname().machine)!
	mut roots := []string{}
	mut implicit := []Directory{}
	if library := selected {
		roots << string(library)
		builtin := os.join_path_single(library, 'builtin')
		if os.is_dir(builtin) {
			implicit << Directory{'builtin', os.real_path(builtin)}
		}
	}
	modules := os.getenv_opt('VMODULES') or {
		os.join_path_single(os.home_dir(), '.vmodules')
	}
	for path in modules.split(os.path_delimiter) {
		root := os.expand_tilde_to_home(path)
		if root == '' || !os.is_dir(root) { continue }
		roots << root
	}
	env := Discovery.new(Disk{}, config, roots)!
	return Discovery{ ...env, implicit: implicit }
}
