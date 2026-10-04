module main

import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { Lexical }
import modules.testkit.semantic { BodyModel }
import modules.vfs { FileId }
import rand

struct BodySample {
mut:
	content  string = 'fn f(seed int, err int) {\n'
	expected map[int]int
	visible  []map[string]int
	declared []map[string]bool
}

fn Campaign.bodies() ! {
	mut sample := BodySample{
		visible:  [{
			'seed': 5
			'err':  15
		}]
		declared: [{
			'seed': true
			'err':  true
		}]
		expected: {
			5:  5
			15: 15
		}
	}
	sample.selection()!
	sample.locked()!
	sample.assembly()!
	sample.reflection()!
	sample.query()
	for _ in 0 .. rand.intn(40)! + 1 {
		sample.statement()!
	}
	for sample.visible.len > 0 {
		sample.close()
	}
	parsed := Parse.file(Lexed.new(sample.content))!
	assert parsed.diagnostics.len == 0, sample.content
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree)!
	binding := Lexical.new(source.bodies[0])
	for offset, target in sample.expected {
		sample.verify(binding, offset, target)
	}
	mutated := Campaign.mutate(sample.content.bytes())!.bytestr()
	recovered := Parse.file(Lexed.new(mutated))!
	BodyModel{mutated}.verify(registry.source(recovered.tree)!)
}

fn (mut s BodySample) statement() ! {
	choice := rand.intn(15)!
	match true {
		choice == 0 { s.open() }
		choice == 1 && s.visible.len > 1 { s.close() }
		choice == 6 { s.guard()! }
		choice == 7 { s.handler()! }
		choice == 8 { s.closure(rand.intn(3)!)! }
		choice == 9 { s.lambda()! }
		choice == 10 { s.selection()! }
		choice == 11 { s.locked()! }
		choice == 12 { s.assembly()! }
		choice == 13 { s.reflection()! }
		choice == 14 { s.query() }
		choice > 1 { s.expression(choice == 2)! }
		else {}
	}
}

fn (mut s BodySample) open() {
	s.content += '{\n'
	s.visible << s.visible.last().clone()
	s.declared << map[string]bool{}
}

fn (mut s BodySample) close() {
	s.content += '}\n'
	s.visible.pop()
	s.declared.pop()
}

fn (mut s BodySample) expression(declaration bool) ! {
	names := ['a', 'b', 'c', 'seed', 'err', 'p', '_']
	name := names[rand.intn(names.len)!]
	scope := s.visible.len - 1
	target := s.visible[scope][name] or { -1 }
	start := s.content.len
	if !declaration {
		s.content += '${name} = ${name}\n'
		s.expected[start] = target
		s.expected[start + name.len + 3] = target
		return
	}
	s.content += '${name} := ${name}\n'
	s.expected[start + name.len + 4] = target
	s.define(name, start)
}

fn (mut s BodySample) define(name string, start int) {
	s.expected[start] = if name == '_' { -1 } else { start }
	if name == '_' {
		return
	}
	scope := s.visible.len - 1
	s.visible[scope][name] = if s.declared[scope][name] { -1 } else { start }
	s.declared[scope][name] = true
}

fn (mut s BodySample) use(name string) {
	scope := s.visible.len - 1
	s.expected[s.content.len] = s.visible[scope][name] or { -1 }
	s.content += name
}

fn (mut s BodySample) guard() ! {
	name := if rand.intn(2)! == 0 { 'a' } else { 'b' }
	s.content += 'if '
	start := s.content.len
	s.content += '${name} := fetch('
	s.use(name)
	s.content += ') '
	s.open()
	s.define(name, start)
	s.use(name)
	s.content += '\n'
	s.expression(false)!
	s.close()
	s.content += 'else '
	s.open()
	scope := s.visible.len - 1
	s.visible[scope]['err'] = -1
	s.declared[scope]['err'] = true
	s.use('err')
	s.content += '\n'
	s.expression(false)!
	s.close()
}

fn (mut s BodySample) handler() ! {
	s.content += 'fetch('
	s.use('err')
	s.content += ') or '
	s.open()
	scope := s.visible.len - 1
	s.visible[scope]['err'] = -1
	s.declared[scope]['err'] = true
	s.use('err')
	s.content += '\n'
	s.expression(false)!
	s.closure(0)!
	s.content += '0\n'
	s.close()
}

fn (mut s BodySample) closure(depth int) ! {
	start := s.content.len
	s.content += 'callback := fn ['
	names := ['seed', 'a', 'err', 'p']
	name := names[rand.intn(names.len)!]
	target := s.visible.last()[name] or { -1 }
	s.use(name)
	s.content += '] ('
	parameter := s.content.len
	s.content += 'p int) '
	s.open()
	s.visible[s.visible.len - 1] = {
		name: target
	}
	s.declared[s.declared.len - 1] = {
		name: true
	}
	s.define('p', parameter)
	s.use(name)
	s.content += '\n'
	s.use('p')
	s.content += '\n'
	s.expression(false)!
	if depth > 0 {
		s.closure(depth - 1)!
	}
	s.close()
	s.define('callback', start)
}

fn (mut s BodySample) lambda() ! {
	s.content += 'apply(|'
	parameter := s.content.len
	s.content += 'p| '
	s.open()
	s.define('p', parameter)
	s.use('p')
	s.content += '\n'
	s.expression(false)!
	s.close()
	s.content += ')\n'
}

fn (s &BodySample) verify(binding &Lexical, offset int, target int) {
	if target < 0 {
		assert binding.definition_at(offset) == none, s.content
		return
	}
	link := binding.definition_at(offset) or { panic(s.content) }
	assert link.target.selection.start == target, s.content
	assert link.source.start == offset
}
