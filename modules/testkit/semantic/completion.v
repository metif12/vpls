module semantic

import modules.analysis { Completions }
import modules.lexer { Kind }

pub fn (m &LocalModel) verify_completion(found Completions,
	expected map[string]int) ! {
	mut names := expected.keys()
	names.sort()
	assert found.candidates.len() <= names.len
	assert found.incomplete == (found.candidates.len() < names.len)
	content := m.file.text.content
	range := found.range
	for slot, name in names[..found.candidates.len()] {
		assert found.candidates[slot].name == name, content
		label := if Kind.word(name).is_keyword() { '@${name}' } else { name }
		changed := content[..range.start] + label + content[range.end..]
		after := LocalModel.new(changed)!
		link := after.project.definition(after.id, range.start) or {
			return error('completion did not bind: ${changed}')
		}
		assert link.target.selection.start == expected[name], changed
	}
}
