module main

import os

fn test_type_binding_targets_and_reference_handles_are_not_interchangeable() {
	directory := @VMODROOT + '/build/type_contracts_${os.getpid()}'
	os.mkdir_all(directory)!
	header := [
		'module main',
		'import modules.hir { TypeId }',
		'import modules.resolve {',
		'Builtin, ParameterId, TypeBinding, TypeBindings',
		'}',
		'fn contract(mut b TypeBindings, typ TypeId, parameter ParameterId) {',
	].join('\n')
	valid := 'b.builtins << TypeBinding[Builtin]{typ, .int_}\n' +
		'b.parameters << TypeBinding[ParameterId]{typ, parameter}'
	sources := {
		'valid':     valid
		'reference': 'b.builtins << TypeBinding[Builtin]{parameter, .int_}'
		'bucket':    'b.builtins << TypeBinding[ParameterId]{typ, parameter}'
		'parameter': 'b.context.parameter(typ)'
	}
	expected := {
		'valid':     ''
		'reference': 'TypeId'
		'bucket':    'cannot append'
		'parameter': 'ParameterId'
	}
	probe := directory + '/contract.v'
	output := directory + '/contract'
	compiler := os.quoted_path(@VEXE)
	flags := '-cc clang -gc none -nocache'
	command := '${compiler} ${flags} -o ${os.quoted_path(output)} ' +
		os.quoted_path(probe)
	for name, body in sources {
		os.write_file(probe, header + '\n' + body + '\n}\nfn main() {}')!
		result := os.execute(command)
		assert (result.exit_code == 0) == (name == 'valid'), result.output
		assert result.output.contains(expected[name]), result.output
	}
}
