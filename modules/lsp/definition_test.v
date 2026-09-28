module lsp

import json2
import modules.text { Position, Range }

fn test_definition_capabilities_and_link_field_names() {
	plain := json2.decode[InitializeParams]('{"capabilities":{}}')!
	assert plain.capabilities.negotiate().definition
	packet := '{"capabilities":{"textDocument":' +
		'{"definition":{"linkSupport":true}}}}'
	client := json2.decode[InitializeParams](packet)!
	assert client.capabilities.text_document?.definition?.link_support
	range := Range{Position{0, 1}, Position{0, 2}}
	link := LocationLink{range, 'file:///中%20x.v', range, range}
	encoded := json2.encode(link)
	assert encoded.contains('"originSelectionRange"')
	assert encoded.contains('"targetSelectionRange"')
	assert encoded.contains('"targetRange"')
	assert encoded.contains('"targetUri"')
	assert json2.decode[LocationLink](encoded)! == link
}
