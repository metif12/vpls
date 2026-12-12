module main

import encoding.utf8
import modules.analysis { Project, Source }
import modules.lsp { LabelOffsets, SignatureOptions }
import modules.project { Module }
import modules.vfs { Store }
import rand

fn Campaign.signature_help() ! {
	count := rand.intn(8)! + 1
	mut parameters := []string{cap: count}
	for index in 0 .. count {
		parameters << 'p${index} int'
	}
	newline := if rand.intn(2)! == 0 { '\n' } else { '\r\n' }
	header := 'fn target[T](/* 中😀 */' + newline +
		parameters.join(', ' + newline) + ') T'
	mut content := '// Docs.' + newline + header + ' {}' + newline
	content += 'fn f() { target[int]('
	mut points := []int{cap: count}
	values := ['1', '[1, 2]', 'unknown(1, 2)', '"a,b"', '{"a": 1, "b": 2}']
	for index in 0 .. count {
		fields := index == count - 1 && rand.intn(3)! == 0
		separator := if fields { newline } else { ', /* , */ ' }
		if index > 0 {
			content += separator
		}
		points << content.len
		content += if fields {
			'a: 1' + newline + 'b: 2'
		} else {
			values[rand.intn(values.len)!]
		}
	}
	complete := rand.intn(2)! == 0
	if complete {
		content += ') }'
	}
	model := SignatureModel{content}
	model.check(header, parameters, points)!
	mutated := Campaign.mutate(content)!
	if utf8.validate_str(mutated) {
		SignatureModel{mutated}.check('', []string{}, []int{})!
	}
}

struct SignatureModel {
	content string
}

fn (m SignatureModel) check(header string, labels []string, points []int) ! {
	mut store := &Store{}
	id := store.open('untitled:signature-model', 1, m.content)!
	view := store.view(id)!
	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[analysis.Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	for active, offset in points {
		site := source.call(offset) or { panic(m.content) }
		help := snapshot.signature(site) or { panic(m.content) }
		assert help.signature == header, m.content
		assert help.active == ?u32(u32(active)), m.content
		assert help.doc_lines() == ['Docs.']
		assert help.parameters.len == labels.len
		report := SignatureOptions{ offsets: true }.report(help)
		m.parameters(report.signatures[0], labels)
	}
	for offset in [0, m.content.len / 2, m.content.len] {
		site := source.call(offset) or { continue }
		help := snapshot.signature(site) or { continue }
		label := help.signature
		mut previous := 0
		for span in help.parameters {
			assert previous <= span.start, m.content
			assert span.start <= span.end && span.end <= label.len, m.content
			previous = span.end
		}
		count := help.parameters.len
		assert (help.active == none) == (count == 0)
		current := help.active or { continue }
		assert current < u32(count)
	}
}

fn (m SignatureModel) parameters(info lsp.SignatureInformation,
	expected []string) {
	runes := info.label.runes()
	mut offsets := []u32{len: runes.len + 1}
	for index, scalar in runes {
		offsets[index + 1] = offsets[index] + 1 + u32(scalar > 0xffff)
	}
	for slot, parameter in info.parameters {
		label := parameter.label as LabelOffsets
		start := offsets.index(label[0])
		end := offsets.index(label[1])
		assert start >= 0 && end >= start, m.content
		assert runes[start..end].string() == expected[slot], m.content
	}
}
