module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }

fn (b Benchmark) run_project_revisions() ! {
	for size in [10, 1000] {
		b.project_revisions(size)!
		b.session_revisions(size)!
	}
}

fn (b Benchmark) project_revisions(size int) ! {
	mut store := Store.new()
	mut modules := []Module[Source]{cap: size}
	mut registries := []Registry{cap: size}
	for slot in 0 .. size {
		uri := 'untitled:revision-${slot}'
		content := 'fn read(value int) int { return value }'
		id := store.open(uri, 1, content)!
		registries << Registry.new(id)
	}
	for slot in 0 .. size {
		view := store.view(registries[slot].file)!
		file := File.new(view.text)!
		source := file.source(view, mut registries[slot])!
		modules << Module[Source]{'mod${slot}', [source]}
	}
	before := store.view(registries[0].file)!
	snapshot := Project.new(before.revision, modules)!
	point := before.text.content.last_index('value') or { panic('query') }
	snapshot.definition(before.id, point) or { panic('missing definition') }
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut version := i32(1)
	mut checksum := u64(0)
	for sampling.next() {
		version++
		prefix := if version % 2 == 0 { '\n' } else { '' }
		edit := Edit{ text: prefix + before.text.content }
		store.change(before.uri, version, [edit], .utf16)!
		inputs := b.revision_sources(modules, store, mut registries[0])!
		after := store.view(before.id)!
		updated := snapshot.revise(after.revision, inputs)!
		offset := point + prefix.len
		hover := updated.hover(before.id, offset) or { panic('hover') }
		checksum += u64(hover.range.start)
	}
	label := 'project/${size}/edit-hover'
	batch.report(label, sampling.elapsed[1..])
	println('${label} checksum=${checksum}')
}

fn (_ Benchmark) revision_sources(modules []Module[Source], store &Store,
	mut registry Registry) ![]Module[Source] {
	mut inputs := []Module[Source]{cap: modules.len}
	for module_input in modules {
		source := module_input.files[0]
		view := store.view(source.view.id)!
		updated := source.reuse(view) or {
			File.new(view.text)!.source(view, mut registry)!
		}
		inputs << Module[Source]{module_input.path, [updated]}
	}
	return inputs
}
