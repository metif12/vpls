module main

import modules.analysis { File, Symbol, SymbolQuery }
import modules.lsp { WorkspaceSymbolParams }
import modules.rpc { Id, Payload, Request }
import modules.testkit.protocol { Client }
import modules.text { Snapshot }
import strings

fn (b Benchmark) run_workspace_symbols() ! {
	for size in [10, 1000] {
		b.workspace_symbol_size(size)!
	}
}

fn (b Benchmark) workspace_symbol_size(size int) ! {
	mut builder := strings.new_builder(size * 32)
	for slot in 0 .. size {
		builder.write_string('struct Item${slot} { value int }\n')
	}
	builder.write_string('fn work() {\n')
	builder.write_string('local := 1\n'.repeat(size))
	builder.write_string('}\n')
	content := builder.str()
	file := File.new(Snapshot.new(content)!)!
	rows := file.symbols()
	queries := ['item9', 'value', 'missing']
	for text in queries {
		query := SymbolQuery.new(text)
		label := 'workspace-symbol/${size}/match-${text}'
		b.symbol_query_sample(rows, query, label)
	}
	mut client := Client.initialize('{}')!
	client.store.open('untitled:workspace-bench', 1, content)!
	params := Payload.from(WorkspaceSymbolParams{ query: 'item9' })
	request := Request{Id(i32(1)), 'workspace/symbol', params}
	batch := Benchmark{int_max(1, b.iterations / 100)}
	label := 'workspace-symbol/${size}/request'
	batch.request_sample(mut client.session, request, label)
	client.session.set_symbol_budget(0)!
	batch.request_sample(mut client.session, request, '${label}-uncached')
}

fn (b Benchmark) symbol_query_sample(rows []Symbol, query SymbolQuery,
	label string) {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		for row in rows {
			checksum += u64(query.matches(row.name))
		}
	}
	b.report(label, sampling.elapsed[1..])
	println('${label} checksum=${checksum}')
}
