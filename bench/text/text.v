module main

import modules.text { EditBuffer, Edit, Position, Range, Snapshot }
import time

fn (b Benchmark) run_text() ! {
	line := "fn sample() { println('中文😀') }\r\n"
	source := line.repeat(10000)
	snapshot := Snapshot.new(source)!
	range := Range{Position{5000, 3}, Position{5000, 9}}
	edit := Edit{range, 'changed'}
	typing := b.scaled(100)
	mut creation := []i64{len: samples_per_run}
	mut editing := []i64{len: samples_per_run}
	mut positions := []i64{len: samples_per_run}
	mut checksum := i64(0)
	for sample in 0 .. samples_per_run {
		mut watch := time.new_stopwatch()
		for _ in 0 .. typing.iterations {
			created := Snapshot.new(source)!
			checksum += created.content.len
		}
		creation[sample] = watch.elapsed().nanoseconds()
		watch.restart()
		for _ in 0 .. typing.iterations {
			mut buffer := EditBuffer(snapshot).apply([edit], .utf16)!
			updated := buffer.snapshot()
			checksum += updated.content.len
		}
		editing[sample] = watch.elapsed().nanoseconds()
		watch.restart()
		for _ in 0 .. b.iterations {
			position := snapshot.position(line.len * 5000 + 3, .utf16)!
			checksum += position.line
		}
		positions[sample] = watch.elapsed().nanoseconds()
	}
	typing.report('text/create', creation[1..])
	typing.report('text/edit', editing[1..])
	b.report('text/position', positions[1..])
	println('text bytes=${source.len}; edits/sample=${typing.iterations}')
	println('text checksum=${checksum}')
}
