module main

import os

fn test_type_binding_targets_and_reference_handles_are_not_interchangeable() {
	directory := @VMODROOT + '/build/type_contracts_${os.getpid()}'
	os.mkdir_all(directory)!
	header := [
		'module main',
		'import modules.ast { Function, Parameter, TypeRef }',
		'import modules.hir {',
		'Item, ParameterList, TypeId, TypeRefs,',
		'TypeName, FileSource, TypeFragment',
		'}',
		'import modules.resolve {',
		'Builtin, DefinitionTarget, ParameterId, TypeBinding, TypeBindings,',
		'TypeResolution, DefinitionLink, World',
		'}',
		'fn contract(mut b TypeBindings, typ TypeId, parameter ParameterId,',
		'item Item, function Function, syntax TypeRef,',
		'parameter_view Parameter, source FileSource, fragment TypeFragment,',
		'world &World) {',
	].join('\n')
	valid := [
		'_ = TypeRefs.lower(function)',
		'_ = TypeRefs.lower(syntax)',
		'_ = TypeBinding[Builtin]{typ, .int_}',
		'_ = TypeBinding[ParameterId]{typ, parameter}',
		'_ = b.target(typ)',
		'_ = b.definition_at(0)',
		'_ = b.references.name_at(0)',
		'_ = source.at(0)',
		'_ = source.fragments',
		'_ = b.references.names',
		'_ = world.bind_at(source, 0)',
		'_ = b.names[0].target.status()',
		'_ = b.names[0].target.candidates[0].id',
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
	rewrite := [
		'r := TypeResolution{...b.names[0].target, state: .bound}',
		'println(r.status())',
	].join('\n')
	source_edit := 'mut view := source\nview.fragments[0] = view.fragments[0]'
	sources := {
		'valid':      valid
		'reference':  '_ = TypeBinding[Builtin]{parameter, .int_}'
		'bucket':     '_ = TypeBinding[Builtin]{typ, parameter}'
		'parameter':  'b.context.parameter(typ)'
		'mutable':    mutation
		'storage':    storage
		'unchecked':  '_ = item.parameters.get(0)'
		'syntax':     '_ = TypeRefs.lower(syntax.syntax)'
		'view':       '_ = TypeRefs.lower(parameter_view)'
		'ordering':   'b.names.clear()'
		'assign':     'mut entries := b.names\nentries[0] = entries[0]'
		'element':    'b.names[0].reference = typ'
		'status':     'r := TypeResolution{state: .bound}\nprintln(r.status())'
		'target':     't := resolve.DefinitionTarget{}\nprintln(t.range())'
		'target_id':  '_ = b.target(parameter)'
		'world':      '_ = b.world'
		'backing':    '_ = b.names.values'
		'candidates': '_ = b.names[0].target.candidates.values'
		'rewrite':    rewrite
		'offset':     '_ = b.definition_at(typ)'
		'name':       'n := hir.TypeName{}\nprintln(n)'
		'link':       'l := resolve.DefinitionLink{}\nprintln(l)'
		'name_index': 'mut refs := b.references\nrefs.names[0] = refs.names[0]'
		'fragments':  source_edit
		'fragment':   '_ = hir.TypeFragment{}'
		'source':     '_ = hir.FileSource{}'
		'position':   '_ = source.at(typ)'
		'locations':  '_ = source.locations'
		'bind_input': '_ = world.bind_at(b.references, 0)'
		'owner':      'fragment.owner = fragment.owner'
	}
	expected := {
		'valid':      ''
		'reference':  'TypeId'
		'bucket':     'Builtin'
		'parameter':  'ParameterId'
		'mutable':    'immutable'
		'storage':    'not public'
		'unchecked':  'get'
		'syntax':     'expected ast.TypeRef or ast.Function'
		'view':       'expected ast.TypeRef or ast.Function'
		'ordering':   'clear'
		'assign':     '[]='
		'element':    'immutable'
		'status':     'TypeLookup'
		'target':     'must be initialized'
		'target_id':  'TypeId'
		'world':      'not public'
		'backing':    'not public'
		'candidates': 'not public'
		'rewrite':    'TypeLookup'
		'offset':     'int'
		'name':       'must be initialized'
		'link':       'must be initialized'
		'name_index': 'immutable'
		'fragments':  'immutable'
		'fragment':   'must be initialized'
		'source':     'must be initialized'
		'position':   'int'
		'locations':  'not public'
		'bind_input': 'FileSource'
		'owner':      'immutable'
	}
	probe := directory + '/contract.v'
	output := directory + '/contract'
	compiler := os.quoted_path(@VEXE)
	flags := '-cc clang -gc none -nocache'
	command := '${compiler} ${flags} -o ${os.quoted_path(output)} ' +
		os.quoted_path(probe)
	ending := '}\nfn main() { println(voidptr(contract)) }'
	for name, body in sources {
		source := [header, body, ending].join('\n')
		os.write_file(probe, source)!
		result := os.execute(command)
		assert (result.exit_code == 0) == (name == 'valid'), result.output
		assert result.output.contains(expected[name]), result.output
	}
}
