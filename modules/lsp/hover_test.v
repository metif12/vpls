module lsp

import json2

fn test_hover_negotiation_respects_client_preference_and_defaults() {
	formats := [
		'{}',
		'{"contentFormat":[]}',
		'{"contentFormat":["unknown"]}',
		'{"contentFormat":["plaintext","markdown"]}',
		'{"contentFormat":["unknown","markdown","plaintext"]}',
	]
	expected := [
		MarkupKind.plaintext,
		.plaintext,
		.plaintext,
		.plaintext,
		.markdown,
	]
	for index, input in formats {
		capability := json2.decode[HoverCapabilities](input)!
		format := MarkupKind.preferred(capability.content_format)
		assert format == expected[index]
	}
	encoded := json2.encode(ClientCapabilities{}.negotiate())
	assert encoded.contains('"hoverProvider":true')
}

fn test_hover_markup_uses_standard_names_and_unambiguous_code_fences() {
	signature := 'const example = "```\nunsafe display\n```"'
	plain := MarkupContent.new(.plaintext, signature, 'Documentation.')
	assert plain.value == signature + '\n\nDocumentation.'
	assert json2.encode(plain).contains('"kind":"plaintext"')
	markdown := MarkupContent.new(.markdown, signature, '')
	assert markdown.value == '````v\n' + signature + '\n````'
	assert json2.encode(markdown).contains('"kind":"markdown"')
	empty_docs := MarkupContent.new(.markdown, 'fn f()', '')
	assert empty_docs.value == '```v\nfn f()\n```'
}
