module main

import encoding.utf8
import modules.analysis { Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.testkit.semantic { ProjectModel }
import modules.vfs { Store }
import rand

struct RegionSample {
mut:
	content  string
	expected map[int]int
}

fn (mut s RegionSample) owner(slot int, kind int) ! {
	prefix := match kind {
		0 { 'const cb${slot} = fn ' }
		1 { '__global cb${slot} = fn ' }
		else { 'struct Box${slot}[T] { callback fn(int) T = fn ' }
	}
	s.content += prefix
	typ := if kind == 2 {
		s.content.last_index('[T]') or { panic('T') } + 1
	} else {
		s.content.index('Item') or { panic('Item') }
	}
	type_name := if kind == 2 { 'T' } else { 'Item' }
	s.content += '('
	parameter := s.content.len
	s.content += 'index int) {\n'
	s.content += 'a := '
	s.array(parameter, type_name, typ)!
	s.content += '\nx := struct { field '
	s.use(type_name, typ)
	s.content += '\n nested struct { inner Item }\n default int = '
	s.use('index', -1)
	s.content += ' }{field: '
	s.use('index', parameter)
	s.content += '}\nafter('
	s.use('index', parameter)
	s.content += ')\n}\n'
	if kind == 2 {
		s.content += '}\n'
	}
}

fn (mut s RegionSample) array(outer int, name string, target int) ! {
	depth := rand.intn(6)! + 1
	mut late := []bool{cap: depth}
	for level in 0 .. depth {
		delayed := rand.intn(2)! == 0
		late << delayed
		index := if level == 0 { outer } else { -1 }
		s.array_open(name, target, index, delayed)
	}
	s.content += 'call(fn ['
	s.use('index', -1)
	s.content += '] () { use('
	s.use('index', -1)
	s.content += ') })'
	for level := depth - 1; level >= 0; level-- {
		index := if level == 0 { outer } else { -1 }
		s.array_close(index, late[level])
	}
}

fn (mut s RegionSample) array_open(name string, target int,
	index int, late bool) {
	s.content += '[]'
	s.use(name, target)
	s.content += '{'
	if !late {
		s.content += 'len: '
		s.use('index', index)
		s.content += ', '
	}
	s.content += 'init: '
}

fn (mut s RegionSample) array_close(index int, late bool) {
	if late {
		s.content += ', len: '
		s.use('index', index)
	}
	s.content += '}'
}

fn (mut s RegionSample) nested_defaults(depth int) {
	s.content += 'struct Holder['
	parameter := s.content.len
	s.content += 'T] {'
	s.content += 'nested struct {'.repeat(depth)
	s.content += 'cb fn(T) T = fn (p '
	s.use('T', parameter)
	s.content += ') '
	s.use('T', parameter)
	s.content += ' { return p }'
	for _ in 0 .. depth {
		s.content += '} = struct { value '
		s.use('T', parameter)
		s.content += ' = make['
		s.use('T', parameter)
		s.content += ']() }{}'
	}
	s.content += '}\n'
}

fn (mut s RegionSample) use(name string, target int) {
	s.expected[s.content.len] = target
	s.content += name
}

fn (s &RegionSample) check(snapshot &Project, source Source,
	offset int, target int) {
	link := snapshot.definition(source.view.id, offset) or {
		assert target < 0, s.content
		return
	}
	assert target >= 0, s.content
	assert link.source.start == offset
	assert link.target.selection.start == target, s.content
	assert link.target.symbol.owner.file == source.view.id
}

fn (mut s RegionSample) enumeration(slot int) ! {
	constant := s.content.index('index =') or { panic('index') }
	count := rand.intn(8)! + 2
	mut names := []string{len: count, init: 'value${index}'}
	mut targets := []int{len: count, init: -1}
	names[0], targets[0] = 'index', constant
	s.content += 'enum Code${slot} {\n'
	for index, name in names {
		s.content += '${name} = '
		prior := rand.intn(index + 1)!
		s.use(names[prior], targets[prior])
		s.content += ' + '
		s.use('index', constant)
		s.content += '\n'
	}
	s.content += '}\n'
}

fn Campaign.regions() ! {
	prefix := '/* 中😀 */ '.repeat(rand.intn(3)!)
	mut sample := RegionSample{
		content: prefix + 'struct Item {}\nconst index = 42\n'
	}
	for slot in 0 .. rand.intn(5)! + 1 {
		sample.owner(slot, rand.intn(3)!)!
		sample.enumeration(slot)!
	}
	sample.nested_defaults(rand.intn(4)! + 1)
	mut store := &Store{}
	id := store.open('untitled:regions', 1, sample.content)!
	view := store.view(id)!
	file := semantic.file(.file, view.text)!
	assert file.syntax.diagnostics.len == 0, sample.content
	mut registry := Registry{ file: id }
	semantics := registry.source(file.syntax.tree)!
	mut regions := semantics.bodies.map(it.range)
	regions.sort(a.start < b.start)
	mut end := 0
	for region in regions {
		assert end <= region.start, sample.content
		end = region.end
	}
	for slot in 1 .. semantics.bodies.len {
		previous := semantics.bodies[slot - 1].owner
		current := semantics.bodies[slot].owner
		assert previous < current
	}
	mut files := analysis.Files.new(store)
	source := files.source(view)!
	inputs := [Module[analysis.Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	for offset, target in sample.expected {
		sample.check(snapshot, source, offset, target)
	}
	ProjectModel{snapshot}.verify(source)
	mutated := Campaign.mutate(sample.content)!
	if utf8.validate_str(mutated) {
		Campaign.project_text(mutated)!
	}
}
