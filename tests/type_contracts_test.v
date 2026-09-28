module main

import os

fn test_type_binding_targets_and_reference_handles_are_not_interchangeable() {
	directory := @VMODROOT + '/build/type_contracts_${os.getpid()}'
	os.mkdir_all(directory)!
	header := [
		'module main',
		'import modules.hir { Item, ParameterList, TypeId }',
		'import modules.resolve {',
		'Builtin, ParameterId, TypeBinding, TypeBindings',
		'}',
		'fn contract(mut b TypeBindings, typ TypeId, parameter ParameterId,',
		'item Item) {',
	].join('\n')
	valid := [
		'b.builtins << TypeBinding[Builtin]{typ, .int_}',
		'b.parameters << TypeBinding[ParameterId]{typ, parameter}',
		'entry := b.context.parameter(parameter)',
		'_ = entry.name',
		'_ = entry.origin',
		'if item.parameters is ParameterList {',
		'  _ = item.parameters.len()',
		'  _ = item.parameters.get(0)',
		'}',
	].join('\n')
	storage := [
		'list := item.parameters as ParameterList',
		'_ = list.values',
	].join('\n')
	mutation := [
		'mut entry := b.context.parameter(parameter)',
		'entry.name = "X"',
	].join('\n')
	sources := {
		'valid':     valid
		'reference': 'b.builtins << TypeBinding[Builtin]{parameter, .int_}'
		'bucket':    'b.builtins << TypeBinding[ParameterId]{typ, parameter}'
		'parameter': 'b.context.parameter(typ)'
		'mutable':   mutation
		'storage':   storage
		'unchecked': '_ = item.parameters.get(0)'
	}
	expected := {
		'valid':     ''
		'reference': 'TypeId'
		'bucket':    'cannot append'
		'parameter': 'ParameterId'
		'mutable':   'immutable'
		'storage':   'not public'
		'unchecked': 'get'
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
