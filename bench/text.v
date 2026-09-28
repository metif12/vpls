module main

import modules.text { Edit, Position, Range, Snapshot }
import time

fn (b Benchmark) run_text() ! {
	line := "fn sample() { println('中文😀') }\r\n"
	source := line.repeat(10000)
	snapshot := Snapshot.new(source)!
	range := Range{Position{5000, 3}, Position{5000, 9}}
	edit := Edit{range, 'changed'}
	typing := Benchmark{int_max(1, b.iterations / 100)}
	mut creation := []i64{}
	mut editing := []i64{}
	mut positions := []i64{}
	mut checksum := i64(0)
	for sample in 0 .. 8 {
		mut watch := time.new_stopwatch()
		for _ in 0 .. typing.iterations {
			created := Snapshot.new(source)!
			checksum += created.content.len
		}
		create_time := watch.elapsed().nanoseconds()
		watch.restart()
		for _ in 0 .. typing.iterations {
			updated := snapshot.edit(edit, .utf16)!
			checksum += updated.content.len
		}
		edit_time := watch.elapsed().nanoseconds()
		watch.restart()
		for _ in 0 .. b.iterations {
			position := snapshot.position(line.len * 5000 + 3, .utf16)!
			checksum += position.line
		}
		position_time := watch.elapsed().nanoseconds()
		if sample == 0 {
			continue
		}
		creation << create_time
		editing << edit_time
		positions << position_time
	}
	typing.report('text/create', creation)
	typing.report('text/edit', editing)
	b.report('text/position', positions)
	println('text bytes=${source.len}; edit iterations/sample=${typing.iterations}')
	println('text checksum=${checksum}')
}
