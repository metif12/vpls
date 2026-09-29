module project

import modules.testkit.filesystem { Memory }

fn test_manifest_values_comments_and_layout() {
	source := "Module /* layout */ { name: 'app' base_url: 'source' " +
		"dependencies: ['one', 'two'] description: '中' tools: [] }"
	manifest := Manifest.parse(source)!
	assert manifest.name == 'app'
	assert manifest.base_url == 'source'
	assert manifest.dependencies == ['one', 'two']
	assert Manifest.parse('Module {}')!.base_url == ''
	assert Manifest.parse("Module { name: '' }")!.name == ''
	assert Manifest.parse('Module { name: "中文" }')!.name == '中文'
	listing := {
		'/app':               ['v.mod', 'source']
		'/app/source':        ['nested']
		'/app/source/nested': []string{}
		'/standard':          []string{}
	}
	contents := {
		'/app/v.mod': source
	}
	fs := Memory{ directories: listing, contents: contents }
	search := Search.read(fs, '/app/source/nested', ['/standard'])!
	assert search.root == '/app'
	assert search.sources == '/app/source'
	assert search.roots == ['/app/source', '/standard']
}

fn test_manifest_rejects_nonliteral_and_mistyped_fields() {
	invalid := [
		'',
		'Other {}',
		'Module {',
		"Module { name: ['app'] }",
		"Module { name: 'a' name: 'b' }",
		"Module { base_url: ['src'] }",
		"Module { dependencies: 'a' }",
		'Module { dependencies: [1] }',
		'Module { name: get_name() }',
		"Module { name: '\${name}' }",
		"Module { name: 'prefix \${name} suffix' }",
		'Module { ...other }',
		"Module { name: 'app' } trailing",
	]
	for source in invalid {
		if _ := Manifest.parse(source) {
			assert false, source
		}
	}
}

fn test_manifest_boundaries_missing_sources_and_canonical_roots() {
	listing := {
		'/':                 ['parent']
		'/parent':           ['v.mod', 'app']
		'/parent/app':       ['.v.mod.stop', 'entry']
		'/parent/app/entry': []string{}
		'/standard':         []string{}
	}
	mut fs := Memory{
		directories: listing
		contents:    {
			'/parent/v.mod': 'invalid'
		}
		aliases:     {
			'/alias': '/standard'
		}
	}
	search := Search.read(fs, '/parent/app/entry', ['/standard', '/alias'])!
	assert search.root == '/parent/app/entry'
	assert search.roots == ['/parent/app/entry', '/standard']
	fs.directories['/parent/app'] = ['v.mod', 'entry']
	fs.contents['/parent/app/v.mod'] = "Module { base_url: 'missing' }"
	if _ := Search.read(fs, '/parent/app/entry', []) {
		assert false
	}
	fs.contents['/parent/app/v.mod'] = "Module { base_url: 'entry' }"
	fs.failures['/parent/app/v.mod'] = true
	if _ := Search.read(fs, '/parent/app/entry', []) {
		assert false
	}
}

fn test_search_recaptures_manifest_changes_and_checks_root_kinds() {
	listing := {
		'/app':        ['v.mod', 'first', 'second']
		'/app/first':  []string{}
		'/app/second': []string{}
	}
	mut fs := Memory{
		directories: listing
		contents:    {
			'/app/v.mod': "Module { base_url: 'first' }"
		}
	}
	first := Search.read(fs, '/app', [])!
	fs.contents['/app/v.mod'] = "Module { base_url: 'second' }"
	second := Search.read(fs, '/app', [])!
	assert first.sources == '/app/first'
	assert second.sources == '/app/second'
	fs.contents['/app/v.mod'] = "Module { base_url: 'v.mod' }"
	if _ := Search.read(fs, '/app', []) {
		assert false
	}
	fs.contents['/app/v.mod'] = 'Module {}'
	if _ := Search.read(fs, '/app', ['/app/v.mod']) {
		assert false
	}
}
