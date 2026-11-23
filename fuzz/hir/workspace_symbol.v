module main

import modules.testkit.semantic
import modules.analysis { Outline }
import modules.lsp { SymbolInformation }
import modules.rpc { Payload }
import modules.testkit.protocol { Client }
import modules.lexer { Pattern }
import modules.text { Snapshot }
import encoding.utf8
import json2
import rand

fn Campaign.workspace_symbols() ! {
	mut client := Client.start('utf-16')!
	count := rand.intn(16)! + 1
	mut names := []string{cap: count}
	mut content := '// 中😀\r\n'
	for slot in 0 .. count {
		name := 'Type${slot}_${rand.intn(10)!}'
		names << name
		content += 'struct ${name} {}\r\n'
	}
	content += 'fn body() { type Hidden = int }'
	names << 'body'
	client.store.open('untitled:model', 1, content)!
	queries := ['', 'TYPE', '${rand.intn(10)!}', 'Hidden', 'not_found']
	for text in queries {
		query := Pattern.folded(text)
		folded := text.to_lower_ascii()
		expected := names.filter(it.to_lower_ascii().contains(folded))
		actual := names.filter(query.contains(it))
		assert actual == expected
		params := '{"query":${json2.encode(text)}}'
		response := client.request('workspace/symbol', params)!
		items := (response.outcome as Payload).decode[[]SymbolInformation]()!
		assert items.map(it.name) == expected
	}
	mutated := Campaign.mutate(content)!
	if utf8.validate_str(mutated) {
		Campaign.symbol_query_mutation(mutated)!
	}
}

fn Campaign.symbol_query_mutation(content string) ! {
	file := semantic.file(.file, Snapshot.new(content)!)!
	rows := Outline.read(file.syntax.tree)!.items
	for row in rows {
		assert row.start <= row.selection_start
		assert row.selection_end <= row.end
		assert row.end <= content.len
		query := Pattern.folded(row.name)
		assert query.contains(row.name)
	}
	alphabet := ['a', 'A', 'b', 'B', '中', '😀', 'Ä', 'ä']
	mut name := ''
	mut query_source := ''
	for _ in 0 .. 32 {
		name += alphabet[rand.intn(alphabet.len)!]
		query_source += alphabet[rand.intn(alphabet.len)!]
	}
	length := rand.intn(8)!
	query_text := query_source.runes()[..length].string()
	query := Pattern.folded(query_text)
	expected := name.to_lower_ascii().contains(query_text.to_lower_ascii())
	assert query.contains(name) == expected
}
