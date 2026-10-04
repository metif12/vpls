module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { FileId, Store }
import rand
import encoding.utf8

struct ReferenceSample {
mut:
	text string
	uses map[int][]int
}

fn (mut s ReferenceSample) declare(prefix string, name string,
	suffix string) int {
	point := s.text.len + prefix.len
	s.text += prefix + name + suffix
	s.uses[point] = []int{}
	return point
}

fn (mut s ReferenceSample) use(target int, prefix string, name string,
	suffix string) {
	point := s.text.len + prefix.len
	s.text += prefix + name + suffix
	s.uses[target] << point
}

fn Campaign.reference_sets() ! {
	mut sample := ReferenceSample{
		text: '/* 中😀 */ '.repeat(rand.intn(4)!)
	}
	field := sample.declare('struct Base { ', 'value', ' int }\n')
	sample.text += 'struct Box { Base }\ntype Alias = Base\n'
	sample.text += 'struct Wrapped { Alias }\n'
	sample.text += 'fn (x Base) read() Base { return x }\n'
	generic := sample.declare('fn f[', 'T', '](')
	sample.text += 'input Box, alias Alias, wrapped Wrapped, scalar '
	sample.use(generic, '', 'T', ') ')
	sample.use(generic, '', 'T', ' {\n')
	local := sample.declare('', 'value', ' := 1\n')
	sample.text += 'wrapped.read().value\n'
	count := 1 + rand.intn(12)!
	for _ in 0 .. count {
		choice := rand.intn(6)!
		match choice {
			0 { sample.use(field, 'input.', 'value', '\n') }
			1 { sample.use(field, 'alias.', 'value', '\n') }
			2 { sample.use(field, 'Box{', 'value', ': 1}\n') }
			3 { sample.use(field, 'input.read().', 'value', '\n') }
			4 { sample.use(field, 'wrapped.', 'value', '\n') }
			else { sample.capture(local) }
		}
	}
	sample.use(generic, 'scalar as ', 'T', '\nreturn scalar }')
	sample.verify()!
	mutated := Campaign.mutate(sample.text.bytes())!.bytestr()
	if utf8.validate_str(mutated) {
		Campaign.project_text(mutated)!
	}
}

fn (mut s ReferenceSample) capture(outer int) {
	s.use(outer, '{ cb := fn [', 'value', '] () { use(')
	s.use(outer, '', 'value', ') }\n')
	shadow := s.declare('', 'value', ' := 2\nuse(')
	s.use(shadow, '', 'value', ') }\n')
}

fn (s ReferenceSample) verify() ! {
	mut store := Store.new()
	id := store.open('untitled:references', 1, s.text)!
	view := store.view(id)!
	mut registry := Registry.new(id)
	file := File.new(view.text)!
	source := file.source(view, mut registry)!
	modules := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, modules)!
	for declaration, _ in s.uses {
		s.check(snapshot, id, declaration)
	}
}

fn (s ReferenceSample) check(snapshot &Project, id FileId, declaration int) {
	uses := s.uses[declaration]
	mut all := [declaration]
	all << uses
	for query in all {
		references := snapshot.references(id, query, true)
		assert references.len() == all.len, s.text
		for slot in 0 .. all.len {
			assert references.get(slot).range.start == all[slot], s.text
		}
		assert snapshot.references(id, query, false).len() == uses.len
	}
}
