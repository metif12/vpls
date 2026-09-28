module main

import os

fn test_project_sources_and_membership_have_distinct_types() {
	directory := @VMODROOT + '/build/project_contracts_${os.getpid()}'
	os.mkdir_all(directory)!
	header := [
		'module main',
		'import modules.analysis { File, Module, Project, Source }',
		'import modules.hir { Registry }',
		'import modules.server { Session }',
		'import modules.vfs { FileId, View }',
		'fn contract(source Source, file &File, view View,',
		'mut registry Registry, mut session Session) ! {',
	].join('\n')
	valid := [
		'_ = file.source(view, mut registry)!',
		'm := Module[Source]{"app", [source]}',
		'p := Project.new(view.revision, [m])!',
		'_ = p.definition(view.id, 0)',
		'_ = source.document()',
		'session.set_modules([Module[FileId]{"app", [view.id]}])!',
	].join('\n')
	sources := {
		'valid':      valid
		'empty':      '_ = analysis.Source{}'
		'view':       '_ = vfs.View{}'
		'registry':   'registry.file = view.id'
		'raw':        '_ = Project.new(0, [Module[FileId]{"app", [view.id]}])!'
		'membership': 'session.set_modules([Module[Source]{"app", [source]}])!'
		'mutable':    'source.view = view'
		'metadata':   '_ = source.view'
		'types':      '_ = source.types'
		'cache':      'p := Project.new(0, []Module[Source]{})!\n_ = p.files'
	}
	expected := {
		'valid':      ''
		'empty':      'must be initialized'
		'view':       'must be initialized'
		'registry':   'immutable'
		'raw':        'expected analyzed project sources'
		'membership': 'FileId'
		'mutable':    'not public'
		'metadata':   'not public'
		'types':      'not public'
		'cache':      'not public'
	}
	probe := directory + '/contract.v'
	output := directory + '/contract'
	compiler := os.quoted_path(@VEXE)
	flags := '-cc clang -gc none -nocache'
	command := '${compiler} ${flags} -o ${os.quoted_path(output)} ' +
		os.quoted_path(probe)
	ending := '}\nfn main() { println(voidptr(contract)) }'
	for name, body in sources {
		os.write_file(probe, [header, body, ending].join('\n'))!
		result := os.execute(command)
		assert (result.exit_code == 0) == (name == 'valid'), result.output
		assert result.output.contains(expected[name]), result.output
	}
}
