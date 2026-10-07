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
		'import modules.ast { ArrayEntry, ValueInitializer,',
		'AssemblyOperand, SelectArm, ReflectionLoop, SqlRegion, EnumBody,',
		'NamePath, NominalHead, FieldLabel, MemberAccess, StaticMethod }',
		'import modules.hir { Body, LocalId, ReferenceId, ScopeId,',
		'BodySource, ReferenceMap, ValueOrigin,',
		'TypeShape, MethodHint, NameSite, LocalSource }',
		'import modules.resolve { SourceBindings, Lexical }',
		'fn contract(body &Body, local LocalId, reference ReferenceId,',
		'scope ScopeId, source BodySource, bindings Lexical,',
		'bound SourceBindings) {',
	].join('\n')
	valid := [
		'_ = body.local(local)',
		'_ = bindings.resolve(reference)',
		'_ = bound.names.len()',
		'_ = bound.names[0].selection',
		'_ = NameSite[LocalId]{id: local, selection: hir.Span{}}',
	].join('\n')
	write_name := 'mut names := bound.names\nnames[0] = names[0]'
	cases := {
		'valid':        valid
		'reference':    '_ = body.local(reference)'
		'local':        '_ = body.reference(local)'
		'scope':        '_ = body.contains(local, scope)'
		'offset':       '_ = bindings.definition_at(reference)'
		'raw':          '_ = body.local(0)'
		'constructor':  '_ = LocalId{}'
		'body':         '_ = Body{}'
		'source':       '_ = BodySource{}'
		'local_source': '_ = LocalSource{}'
		'backing':      '_ = bindings.index'
		'origin':       '_ = source.selection(reference)'
		'mutable':      'body.locals[0].name = "other"'
		'capture':      '_ = body.captures.get(reference)'
		'capture_data': '_ = body.captures.values'
		'local_type':   '_ = body.types.get(reference)'
		'type_data':    '_ = body.types.values'
		'optional':     '_ = source.selection(local).start'
		'visibility':   '_ = body.visibility(reference, local)'
		'bound':        '_ = bound.definition_at(reference)'
		'bound_data':   '_ = bound.names.values'
		'bound_write':  write_name
		'precedence':   '_ = body.local(local).precedes(local)'
		'initializer':  '_ = ValueInitializer{}'
		'array_entry':  '_ = ArrayEntry{}'
		'select_arm':   '_ = SelectArm{}'
		'asm_operand':  '_ = AssemblyOperand{}'
		'reflection':   '_ = ReflectionLoop{}'
		'sql_region':   '_ = SqlRegion{}'
		'enumeration':  '_ = EnumBody{}'
		'name_path':    '_ = NamePath{}'
		'nominal_head': '_ = NominalHead{}'
		'field_label':  '_ = FieldLabel{}'
		'ref_map':      'm := ReferenceMap.new[int](body)\n_ = m.get(local)'
		'ref_cache':    '_ = ReferenceMap[int]{}'
		'value_origin': '_ = ValueOrigin{}'
		'origin_id':    '_ = ValueOrigin{reference: local}'
		'member_view':  '_ = MemberAccess{}'
		'annotation':   '_ = body.annotation(local)'
		'projection':   '_ = body.projections'
		'shape':        '_ = TypeShape{}'
		'shape_data':   '_ = body.annotation(reference).layers'
		'method_view':  '_ = StaticMethod{}'
		'method_hint':  '_ = MethodHint{}'
		'site_id':      '_ = NameSite[LocalId]{selection: hir.Span{}}'
		'site_range':   '_ = NameSite[LocalId]{id: local}'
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
		'local_source': 'must be initialized'
		'backing':      'not public'
		'origin':       'LocalId'
		'mutable':      'immutable'
		'capture':      'LocalId'
		'capture_data': 'not public'
		'local_type':   'LocalId'
		'type_data':    'not public'
		'optional':     'Option'
		'visibility':   'LocalId'
		'bound':        'int'
		'bound_data':   'not public'
		'bound_write':  '[]='
		'precedence':   'ReferenceId'
		'initializer':  'must be initialized'
		'array_entry':  'must be initialized'
		'select_arm':   'must be initialized'
		'asm_operand':  'must be initialized'
		'reflection':   'must be initialized'
		'sql_region':   'must be initialized'
		'enumeration':  'must be initialized'
		'name_path':    'must be initialized'
		'nominal_head': 'must be initialized'
		'field_label':  'must be initialized'
		'ref_map':      'ReferenceId'
		'ref_cache':    'must be initialized'
		'value_origin': 'must be initialized'
		'origin_id':    'ReferenceId'
		'member_view':  'must be initialized'
		'annotation':   'ReferenceId'
		'projection':   'not public'
		'shape':        'must be initialized'
		'shape_data':   'not public'
		'method_view':  'must be initialized'
		'method_hint':  'must be initialized'
		'site_id':      'must be initialized'
		'site_range':   'must be initialized'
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
