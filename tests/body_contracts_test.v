module main

import os

fn test_body_handles_and_semantic_inputs_are_not_interchangeable() {
	directory := @VMODROOT + '/build/body_contracts_${os.getpid()}'
	os.mkdir_all(directory)!
	defer {
		os.rmdir_all(directory) or {}
	}
	header := [
		'module main',
		'import modules.hir { Body, LocalId, ReferenceId, ScopeId,',
		'BodySource }',
		'import modules.resolve { Lexical }',
		'fn contract(body &Body, local LocalId, reference ReferenceId,',
		'scope ScopeId, source BodySource, bindings Lexical) {',
	].join('\n')
	cases := {
		'valid':        '_ = body.local(local)\n_ = bindings.resolve(reference)'
		'reference':    '_ = body.local(reference)'
		'local':        '_ = body.reference(local)'
		'scope':        '_ = body.contains(local, scope)'
		'offset':       '_ = bindings.definition_at(reference)'
		'raw':          '_ = body.local(0)'
		'constructor':  '_ = LocalId{}'
		'body':         '_ = Body{}'
		'source':       '_ = BodySource{}'
		'backing':      '_ = bindings.entries'
		'origin':       '_ = source.selection(reference)'
		'mutable':      'body.locals[0].name = "other"'
		'capture':      '_ = body.captures.get(reference)'
		'capture_data': '_ = body.captures.values'
		'optional':     '_ = source.selection(local).start'
		'visibility':   '_ = body.visibility(reference, local)'
	}
	expected := {
		'valid':        ''
		'reference':    'LocalId'
		'local':        'ReferenceId'
		'scope':        'ScopeId'
		'offset':       'int'
		'raw':          'LocalId'
		'constructor':  'must be initialized'
		'body':         'must be initialized'
		'source':       'must be initialized'
		'backing':      'not public'
		'origin':       'LocalId'
		'mutable':      'immutable'
		'capture':      'LocalId'
		'capture_data': 'not public'
		'optional':     'Option'
		'visibility':   'LocalId'
	}
	path := directory + '/contract.v'
	compiler := os.quoted_path(@VEXE)
	command := '${compiler} -check -nocache ${os.quoted_path(path)}'
	ending := '}\nfn main() { println(voidptr(contract)) }'
	for name, body in cases {
		os.write_file(path, [header, body, ending].join('\n'))!
		result := os.execute(command)
		succeeded := result.exit_code == 0
		assert succeeded == (name == 'valid'), '${name}: ${result.output}'
		assert result.output.contains(expected[name]), result.output
	}
}
