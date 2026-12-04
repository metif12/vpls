module lsp

import json2
import modules.analysis { Description }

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
	info := Description{signature, '// Documentation.'}
	plain := MarkupKind.plaintext.describe(info, '')
	assert plain.value == signature + '\n\nDocumentation.'
	assert json2.encode(plain).contains('"kind":"plaintext"')
	bare := Description{ signature: signature }
	markdown := MarkupKind.markdown.describe(bare, '')
	assert markdown.value == '````v\n' + signature + '\n````'
	assert json2.encode(markdown).contains('"kind":"markdown"')
}

fn test_documentation_preserves_prose_breaks_and_verbatim_code() {
	lines := ['Message.', 'Example:', '```v', 'one', 'two', '```', '', '    code']
	docs := Description{ comments: lines.map('// ' + it).join('\n') }
	markdown := MarkupKind.markdown.documentation(docs)?
	assert markdown.value == 'Message.  \nExample:\n```v\none\ntwo\n```\n\n    code'
	assert MarkupKind.plaintext.documentation(docs)?.value == lines.join('\n')
}
