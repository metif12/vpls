module main

import os

fn test_project_sources_and_membership_have_distinct_types() {
	directory := @VMODROOT + '/build/project_contracts_${os.getpid()}'
	os.mkdir_all(directory)!
	header := [
		'module main',
		'import modules.analysis { File, Project, Source }',
		'import modules.project { Membership, Module }',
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
		'_ = p.type_definition(view.id, 0)',
		'_ = source.view',
		'member := Membership.new([Module[FileId]{"app", [view.id]}])!',
		'_ = view.id in member.owners',
		'session.set_modules(member)',
	].join('\n')
	member := 'mut m := Membership.new([Module[FileId]{"x", [view.id]}])!'
	sources := {
		'valid':      valid
		'empty':      '_ = analysis.Source{}'
		'view':       '_ = vfs.View{}'
		'registry':   'registry.file = view.id'
		'raw':        '_ = Project.new(0, [Module[FileId]{"app", [view.id]}])!'
		'revise':     'p := Project.new(0, []Module[Source]{})!\n' +
			'_ = p.revise(0, [Module[FileId]{"app", [view.id]}])!'
		'membership': 'session.set_modules([source])'
		'mutable':    'mut copy := source\ncopy.view = view'
		'types':      '_ = source.index'
		'cache':      'p := Project.new(0, []Module[Source]{})!\n_ = p.files'
		'config':     '_ = project.BuildConfig{}'
		'build_os':   '_ = project.BuildConfig.new()'
		'build_arch': '_ = project.BuildConfig.new(.linux)'
		'captured':   '_ = project.Workspace{}'
		'search':     '_ = project.Search{}'
		'manifest':   '_ = project.Manifest{}'
		'raw_load':   'session.install_workspace([view])!'
		'members':    '_ = project.Membership{}'
		'resolved':   '_ = project.ResolvedModule{}'
		'scope':      '_ = project.ModuleScope{}'
		'batch':      '_ = project.WorkspaceSet{}'
		'session':    '_ = Session.new()'
		'owners':     member + '\nm.owners[view.id] = project.empty_scope'
		'wrong_ids':  'm := [Module[Source]{"x", [source]}]\n' +
			'_ = Membership.new(m)!'
	}
	expected := {
		'valid':      ''
		'empty':      'must be initialized'
		'view':       'must be initialized'
		'registry':   'immutable'
		'raw':        'expected analyzed project sources'
		'revise':     'expected analyzed project sources'
		'membership': 'Membership'
		'mutable':    'immutable'
		'types':      'not public'
		'cache':      'not public'
		'config':     'must be initialized'
		'build_os':   'argument'
		'build_arch': 'argument'
		'captured':   'must be initialized'
		'search':     'must be initialized'
		'manifest':   'must be initialized'
		'raw_load':   'Workspace'
		'members':    'must be initialized'
		'resolved':   '@[noinit]'
		'scope':      '@[noinit]'
		'batch':      'must be initialized'
		'session':    'argument'
		'owners':     'immutable'
		'wrong_ids':  'FileId'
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
