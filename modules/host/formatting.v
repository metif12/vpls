module host

import modules.task { Control }
import modules.formatting { Document }
import modules.task.process
import os
import rand
import strings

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
