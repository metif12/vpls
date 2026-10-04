module lsp

import json2

fn test_reference_capabilities_and_required_context_are_standard_fields() {
	capabilities := ClientCapabilities{}.negotiate()
	assert capabilities.references
	assert capabilities.document_highlights
	encoded := json2.encode(capabilities)
	assert encoded.contains('"referencesProvider":true')
	assert encoded.contains('"documentHighlightProvider":true')
	payload := '{"textDocument":{"uri":"untitled:ref"},' +
		'"position":{"line":0,"character":0},' +
		'"context":{"includeDeclaration":false}}'
	params := json2.decode[ReferenceParams](payload)!
	assert !params.context.include_declaration
	assert params.text_document.uri == 'untitled:ref'
}
