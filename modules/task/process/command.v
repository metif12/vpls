module process

import modules.task { Control }
import os
import time

pub struct Command {
pub:
	program     string @[required]
	args        []string
	environment ?map[string]string
	stdin_path  ?string
}

pub fn (cmd Command) run(control Control, stdout ?fn (string)) ! {
	control.poll(0)!
	mut child := os.new_process(cmd.program)
	child.set_args(cmd.args)
	if env := cmd.environment { child.set_environment(env) }
	if input := cmd.stdin_path { child.set_stdin_path(input) }
	child.set_redirect_stdio()
	child.use_pgroup = true
	child.run()
	defer { child.close() }
	if child.pid <= 0 { return error('could not start ${cmd.program}') }
	write := stdout or { fn (_ string) {} }
	for {
		if control.checkpoint(0) {
			child.signal_pgkill()
			child.signal_kill()
			break
		}
		active := child.is_alive()
		drained := child.pipe_read(.stderr) != none
		if data := child.pipe_read(.stdout) {
			write(data)
			continue
		}
		if drained { continue }
		if !active { break }
		time.sleep(time.millisecond)
	}
	child.wait()
	control.poll(0)!
	if child.code != 0 {
		return error('${cmd.program} exited with code ${child.code}')
	}
}
