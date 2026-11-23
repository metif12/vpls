module main

import os

fn main() {
	args := os.args[1..]
	name := args[0] or { '' }
	if name.starts_with('--') {
		Campaign.command(name, args[1..])!
	} else {
		Suite.all.generate(args)!
	}
}
