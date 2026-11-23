module main

import modules.hir { Registry, Body }
import modules.parser { EntryPoint }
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

type BodyStatement = fn (mut BodySample) !

const body_statements = map[int]BodyStatement{
	6:  BodySample.guard
	7:  BodySample.handler
	9:  BodySample.lambda
	10: BodySample.selection
	11: BodySample.locked
	12: BodySample.assembly
	13: BodySample.reflection
}

fn (mut s BodySample) statement() ! {
	choice := rand.intn(15)!
	if rule := body_statements[choice] {
		rule(mut s)!
		return
	}
	if choice == 1 && s.visible.len == 1 { return }
	match choice {
		0 { s.open() }
		1 { s.close() }
		2...5 { s.expression(choice == 2)! }
		8 { s.closure(rand.intn(3)!)! }
		else { s.query() }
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

fn (s &BodySample) verify(binding &Body, offset int, target int) {
	if target < 0 {
		assert binding.definition_at(offset) == none, s.content
		return
	}
	link := (binding.definition_at(offset) or { panic(s.content) }).link
	assert link.target.selection.start == target, s.content
	assert link.source.start == offset
}

fn (mut s BodySample) selection() ! {
	names := ['seed', 'a', 'err', 'p', '_']
	name := names[rand.intn(names.len)!]
	s.content += 'select {\n'
	start := s.content.len
	s.content += '${name} := <-channel('
	s.use(name)
	s.content += ') '
	s.open()
	s.define(name, start)
	s.use(name)
	s.content += '\n'
	s.expression(true)!
	s.assembly()!
	s.close()
	s.use(name)
	s.content += ' = <-channel('
	s.use(name)
	s.content += ') '
	s.open()
	s.use(name)
	s.content += '\n'
	s.close()
	s.content += 'output <- '
	s.use(name)
	s.content += ' '
	s.open()
	s.use(name)
	s.content += '\n'
	s.close()
	s.content += 'else '
	s.open()
	s.use(name)
	s.content += '\n'
	s.close()
	s.content += '}\n'
}

fn (mut s BodySample) locked() ! {
	s.content += 'lock '
	s.use('seed')
	s.content += '; rlock '
	s.use('err')
	s.content += ' '
	s.open()
	s.expression(true)!
	s.closure(0)!
	s.close()
}

fn (mut s BodySample) assembly() ! {
	s.content += 'asm amd64 {\n'
	s.machine_name('seed')
	s.content += ':\n mov '
	s.machine_name('seed')
	s.content += ', '
	s.machine_name('err')
	s.content += '\n; "=r" ('
	s.use('seed')
	s.content += ') as '
	s.machine_name('err')
	s.content += '\n; "r" ('
	s.use('err')
	s.content += ') as '
	s.machine_name('seed')
	s.content += '\n"r" ('
	s.lambda()!
	s.content += ')\n; '
	s.machine_name('seed')
	s.content += '\n; '
	s.machine_name('err')
	s.content += '\n}\n'
}

fn (mut s BodySample) machine_name(name string) {
	s.expected[s.content.len] = -1
	s.content += name
}

fn (mut s BodySample) reflection() ! {
	names := ['seed', 'err', 'field', '_']
	name := names[rand.intn(names.len)!]
	s.content += '\$for '
	start := s.content.len
	s.content += '${name} in '
	s.use('seed')
	s.content += '.fields '
	s.open()
	s.define(name, start)
	s.use('err')
	s.content += '.\$('
	s.use(name)
	s.content += '.name)\n'
	s.closure(0)!
	s.query()
	s.content += '\$if '
	s.machine_name('seed')
	s.content += ' '
	s.open()
	s.expression(true)!
	s.close()
	s.content += '\$else '
	s.open()
	s.expression(false)!
	s.close()
	s.close()
	s.use(name)
	s.content += '\n'
}

fn (mut s BodySample) query() {
	s.content += 'sql '
	s.use('seed')
	s.content += ' {\ninsert '
	s.use('err')
	s.content += ' into Row\nselect '
	s.machine_name('err')
	s.content += ' from Row where '
	s.machine_name('seed')
	s.content += ' == '
	s.machine_name('err')
	s.content += '\nlimit '
	s.use('seed')
	s.content += ' offset '
	s.use('err')
	s.content += '\ndynamic update Row set '
	s.use('seed')
	s.content += '\nupdate Row set seed = '
	s.machine_name('err')
	s.content += '\n}\n'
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
	parsed := EntryPoint.file.source(sample.content)!
	assert parsed.diagnostics.len == 0, sample.content
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	body := source.bodies[0]
	for offset, target in sample.expected {
		sample.verify(body, offset, target)
	}
	mutated := Campaign.mutate(sample.content)!
	recovered := EntryPoint.file.source(mutated)!
	BodyModel{mutated}.verify(registry.source(recovered.tree)!)
}
