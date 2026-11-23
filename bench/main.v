module main

import os

fn main() {
	args := os.args[1..]
	if suite := Suite.from_string(args[0] or { '' }) {
		suite.run(args[1..])!
	} else {
		Suite.all.run(args)!
	}
}
