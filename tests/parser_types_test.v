module main

import os

fn test_parser_type_contracts() {
	directory := @VMODROOT + '/build/parser_types_${os.getpid()}'
	if os.exists(directory) {
		os.rmdir_all(directory)!
	}
	os.mkdir_all(directory)!
	source := @VMODROOT + '/modules/parser'
	os.cp(source + '/v.mod', directory + '/v.mod')!
	for path in os.walk_ext(source, '.v') {
		if path.ends_with('_test.v') {
			continue
		}
		target := directory + path[source.len..]
		os.mkdir_all(os.dir(target))!
		os.cp(path, target)!
	}
	mut sources := map[string]string{}
	sources['valid'] = 'next := p.read(Expression{}, Parser.expression,' +
		' Expression{}, contract_receiver)\np.drive(next)'
	sources['checkpoint'] = 'p.progress(p.events.start())'
	sources['marker'] = 'p.events.complete(p.checkpoint(), .name)'
	sources['completed'] = 'p.events.precede(p.events.start())'
	sources['missing'] = 'p.tail(Expression{})'
	sources['construct'] = '_ := Completed{}'
	sources['uninitialized'] = '_ := Marker{}'
	sources['receiver'] = 'p.call(Expression{}, Parser.expression,' +
		' Expression{}, contract_receiver)'
	sources['state'] = 'p.read(Expression{}, Parser.expression,' +
		' p.events.start(), contract_receiver)'
	sources['pool'] = 'mut pool := p.machine.pool[Invocation[Node]]()\n' +
		'pool.items << Invocation[bool]{true, Parser.attributes}'
	sources['unregistered'] = '_ := p.machine.pool[int]()'
	mut expected := map[string]string{}
	expected['checkpoint'] = 'parser.Checkpoint'
	expected['marker'] = 'syntax.Marker'
	expected['completed'] = 'syntax.Completed'
	expected['missing'] = 'expected 2 arguments'
	expected['construct'] = 'must be initialized'
	expected['uninitialized'] = 'must be initialized'
	expected['receiver'] = 'incompatible function pointer'
	expected['state'] = 'incompatible function pointer'
	expected['pool'] = 'cannot append'
	expected['unregistered'] = 'unsupported parser frame'
	header := 'module parser\nimport modules.lexer { Lexed }\n' +
		'import modules.syntax { Completed, Marker }\n' +
		'fn contract_receiver(mut p Parser, state Expression,\n' +
		'node Completed) Dispatch { return p.emit(node) }\n' +
		'fn test_contract() {\n' +
		"mut p := Parser{input: Lexed.new('x')}\n"
	probe := directory + '/contract_test.v'
	output := directory + '/contract'
	compiler := os.quoted_path(@VEXE)
	flags := '-cc clang -gc none -nocache'
	command := '${compiler} ${flags} -o ${os.quoted_path(output)} ' +
		os.quoted_path(probe)
	for name, body in sources {
		os.write_file(probe, header + body + '\n}\n')!
		result := os.execute(command)
		if name == 'valid' {
			assert result.exit_code == 0, result.output
			continue
		}
		assert result.exit_code != 0, name
		assert result.output.contains(expected[name]), result.output
	}
}
