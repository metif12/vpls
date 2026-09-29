module main

import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { Lexical }
import modules.testkit.bodymodel { Model }
import modules.vfs { FileId }
import rand

struct BodySample {
mut:
	content  string = 'fn f(seed int) {\n'
	expected map[int]int
	visible  []map[string]int
	declared []map[string]bool
}

fn Campaign.bodies() ! {
	mut sample := BodySample{
		visible:  [{
			'seed': 5
		}]
		declared: [{
			'seed': true
		}]
		expected: {
			5: 5
		}
	}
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
	Model{mutated}.verify(registry.source(recovered.tree)!)
}

fn (mut s BodySample) statement() ! {
	choice := rand.intn(6)!
	match true {
		choice == 0 { s.open() }
		choice == 1 && s.visible.len > 1 { s.close() }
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
	names := ['a', 'b', 'c', 'seed', '_']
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
	s.expected[start] = if name == '_' { -1 } else { start }
	if name == '_' {
		return
	}
	s.visible[scope][name] = if s.declared[scope][name] { -1 } else { start }
	s.declared[scope][name] = true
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
