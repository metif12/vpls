module main

import encoding.utf8
import modules.lexer { Identifier }
import modules.testkit.semantic { LocalModel }
import rand

fn Campaign.local_rename() ! {
	reads := [4]
	captures := [8, 24]
	fragments := {
		'use(value)\n':                        reads
		'{ value := 1\nuse(value) }\n':        []int{}
		'use(fn [value] () { use(value) })\n': captures
	}
	choices := fragments.keys()
	name := Identifier.new('renamed_${rand.intn(10)!}')!
	mut content := 'fn f(value int) {\n'
	declaration := content.index('value') or { panic('missing parameter') }
	mut expected := [declaration]
	for _ in 0 .. rand.intn(12)! + 1 {
		fragment := choices[rand.intn(choices.len)!]
		base := content.len
		expected << fragments[fragment].map(it + base)
		content += fragment
	}
	conflict := rand.intn(3)! == 0
	content += if conflict { 'use(${name.text})\n}' } else { '}' }
	Campaign.rename_mutation(content, name)!
	model := LocalModel.new(content)!
	source := model.project.source(model.id) or {
		return error('missing source')
	}
	binding := source.local(declaration, none) or {
		return error('missing local')
	}
	target := binding.prepare_rename(model.file)!
	ranges := target.edits(name) or {
		assert conflict, '${content}\n${err}'
		return
	}
	assert !conflict, content
	assert ranges.len == expected.len, content
	for slot in 0 .. ranges.len {
		assert ranges[slot].start == expected[slot], content
	}
	model.verify(ranges, name)!
}

fn Campaign.rename_mutation(content string, name Identifier) ! {
	mutated := Campaign.mutate(content)!
	if !utf8.validate_str(mutated) { return }
	model := LocalModel.new(mutated)!
	syntax := model.file.syntax
	if syntax.diagnostics.len + syntax.lexical.len > 0 {
		return
	}
	source := model.project.source(model.id) or {
		return error('missing source')
	}
	point := mutated.index('value') or { return }
	binding := source.local(point, none) or { return }
	target := binding.prepare_rename(model.file) or {
		return
	}
	ranges := target.edits(name) or { return }
	model.verify(ranges, name)!
}
