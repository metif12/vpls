module main

import modules.testkit.editor { Client }
import modules.testkit.diagnostics { Model }
import modules.lsp { FullDiagnosticReport }
import modules.rpc { Payload }
import os

fn Campaign.diagnostic_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut client := Client.start('utf-16')!
	mut count := 0
	for path in paths {
		source := os.read_file(path)!
		client.store.set_disk('untitled:corpus', source)!
		params := '{"textDocument":{"uri":"untitled:corpus"}}'
		response := client.request('textDocument/diagnostic', params)!
		payload := response.outcome as Payload
		report := payload.decode[FullDiagnosticReport]()!
		model := Model{source, .utf16}
		model.verify(report)!
		count += report.items.len
		println('file\t${path}\t${source.len}\t${report.items.len}')
	}
	println('files=${paths.len}; diagnostics=${count}')
}
