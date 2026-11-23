module main

import encoding.utf8
import modules.testkit.semantic { LocalModel }
import rand

fn Campaign.local_completion() ! {
	mut content := 'fn f(parameter int) {\n'
	mut expected := {
		'parameter': 5
	}
	for index in 0 .. rand.intn(6)! {
		name := 'local_${index}'
		expected[name] = content.len
		content += '${name} := parameter\n'
	}
	content += '{ hidden := 1 }\n'
	closures := [
		'',
		'use(fn () {\n',
		'use(fn [parameter] () {\n',
	]
	closure := rand.intn(closures.len)!
	content += closures[closure]
	if closure > 0 {
		expected.clear()
	}
	if closure == 2 {
		expected['parameter'] = 5
	}
	content += '{\n'
	if closure == 0 && rand.intn(2)! == 0 {
		expected['parameter'] = content.len
		content += 'parameter := 2\n'
	}
	openings := ['use(', 'items[', 'items[..', 'items[0+']
	closing := [')', ']', ']', ']']
	site := rand.intn(openings.len)!
	content += openings[site]
	start := content.len
	prefixes := ['', 'l', 'local_', 'pa', 'missing']
	prefix := prefixes[rand.intn(prefixes.len)!]
	offset := start + prefix.len
	content += if prefix.len == 0 { '' } else { prefix + 'suffix' }
	content += closing[site] + '\nfuture := 1\n}'
	content += if closure == 0 { '\n}' } else { '\n})\n}' }
	for name, _ in expected {
		if !name.starts_with(prefix) {
			expected.delete(name)
		}
	}
	model := LocalModel.new(content)!
	source := model.project.source(model.id) or {
		return error('missing completion source')
	}
	limit := rand.intn(4)! + 1
	found := source.completions(offset, limit)!
	assert found.range.start == start
	model.verify_completion(found, expected)!
	Campaign.completion_mutation(content)!
}

fn Campaign.completion_mutation(content string) ! {
	mutated := Campaign.mutate(content)!
	if !utf8.validate_str(mutated) {
		return
	}
	model := LocalModel.new(mutated)!
	source := model.project.source(model.id) or {
		return error('missing completion source')
	}
	offset := rand.intn(mutated.len + 1)!
	model.file.text.position(offset, .utf8) or { return }
	first := source.completions(offset, 8)!
	second := source.completions(offset, 8)!
	assert first == second
	assert first.range.start <= offset
	assert first.range.end >= offset
	assert first.range.end <= mutated.len
	assert first.candidates.len <= 8
}
