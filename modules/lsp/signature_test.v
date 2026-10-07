module lsp

import json2
import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { Store }

fn test_signature_capabilities_and_utf16_label_offsets() {
	capability := '{"signatureInformation":{' +
		'"documentationFormat":["unknown","markdown"],' +
		'"parameterInformation":{"labelOffsetSupport":true}}}'
	options := json2.decode[SignatureCapabilities](capability)!.options()
	assert options.format == .markdown
	assert options.offsets
	assert SignatureCapabilities{}.options() == SignatureOptions{}
	mut store := Store.new()
	content := '// **Docs**.\nfn target(\n' +
		'/* 中😀 */ first int, second string) {}\n' +
		'fn f() { target(1, "x") }'
	id := store.open('untitled:signature-protocol', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	call := snapshot.call(id, file, content.last_index('"x"')?)?
	help := call.signature(file)!
	report := options.report[LabelOffsets](help)
	assert report.active_signature == 0
	assert report.active_parameter? == 1
	info := report.signatures[0]
	assert info.documentation?.value == '**Docs**.'
	assert info.documentation?.kind == .markdown
	plain := SignatureOptions{}.report[string](help).signatures[0]
	for slot, parameter in info.parameters {
		range := parameter.label
		span := help.parameters[slot]
		prefix := info.label[..span.start].runes()
		value := info.label[span.start..span.end]
		start := prefix.len + prefix.filter(it > 0xffff).len
		runes := value.runes()
		length := runes.len + runes.filter(it > 0xffff).len
		assert range == LabelOffsets([u32(start), u32(start + length)]!)
		assert plain.parameters[slot].label == value
	}
	encoded := json2.encode(report)
	assert encoded.contains('"activeParameter":1')
	decoded := json2.decode[SignatureHelp[LabelOffsets]](encoded)!
	assert decoded.signatures[0].label == info.label
}

fn test_signature_empty_parameters_omit_active_parameter_and_documentation() {
	mut store := Store.new()
	content := 'fn zero() {}\nfn f() { zero() }'
	id := store.open('untitled:zero', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	call := snapshot.call(id, file, content.last_index(')')?)?
	report := SignatureOptions{}.report[string](call.signature(file)!)
	encoded := json2.encode(report)
	assert !encoded.contains('activeParameter')
	assert !encoded.contains('documentation')
	assert report.signatures[0].parameters.len == 0
	provider := json2.encode(ClientCapabilities{}.negotiate())
	assert provider.contains('"signatureHelpProvider"')
	assert provider.contains('"triggerCharacters":["(",","]')
}
