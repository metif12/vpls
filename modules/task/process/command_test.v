module process

import os
import strings
import modules.task { Control }

fn test_output_drains_both_streams_and_preserves_binary_stdout() {
	$if windows {
		return
	}
	sh := os.find_abs_path_of_executable('sh')!
	script := 'head -c 262144 /dev/zero >&2; head -c 131072 /dev/zero'
	cmd := Command{ program: sh, args: ['-c', script] }
	mut bytes := strings.new_builder(0)
	cmd.run(Control{}, bytes.write_string)!
	assert bytes.str() == '\0'.repeat(131072)
}
