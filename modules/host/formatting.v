module host

import modules.project { LocalPath }
import modules.task { Control }
import modules.formatting { Document }
import modules.task.process
import os
import rand

pub fn (v Compiler) format(document Document, control Control) !string {
	source := document.content
	if source.len == 0 { return source }
	local := LocalPath.from_uri(document.uri) or { LocalPath('source.v') }
	if local.contains('_vfmt_off') { return source }
	name := os.file_name(local)
	folder := os.join_path(os.temp_dir(), 'vpls-fmt-' + rand.uuid_v4())
	os.mkdir(folder, mode: 0o700)!
	defer { os.rmdir_all(folder) or {} }
	ext := os.file_ext(name)
	file := if ext in ['.v', '.vv', '.vsh'] { name } else { 'source.v' }
	path := os.join_path(folder, file)
	os.write_file(path, source)!
	mut environment := os.environ()
	environment.delete('VEXE')
	environment['VTMP'] = folder
	args := ['fmt', '-no-migrate-json2', '-w', path]
	command := process.Command{v, args, environment}
	command.run(control, none)!
	return os.read_file(path)
}
