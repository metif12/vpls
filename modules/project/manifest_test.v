module project

import modules.testkit.io { Memory }

fn test_manifest_values_comments_and_layout() {
	source := "Module /* layout */ { name: 'app' base_url: 'source' " +
		"dependencies: ['one', 'two'] description: '中' tools: [] }"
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
	search := capture_search(fs, '/app/source/nested', ['/standard'])!
	assert search.root == '/app'
	assert search.paths == ['/app/source', '/standard']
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
	search := capture_search(fs, '/parent/app/entry', ['/standard', '/alias'])!
	assert search.root == '/parent/app/entry'
	assert search.paths == ['/parent/app/entry', '/standard']
	fs.directories['/parent/app'] = ['v.mod', 'entry']
	fs.contents['/parent/app/v.mod'] = "Module { base_url: 'missing' }"
	if _ := capture_search(fs, '/parent/app/entry', []) {
		assert false
	}
	fs.contents['/parent/app/v.mod'] = "Module { base_url: 'entry' }"
	fs.failures['/parent/app/v.mod'] = true
	if _ := capture_search(fs, '/parent/app/entry', []) {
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
	first := capture_search(fs, '/app', [])!
	fs.contents['/app/v.mod'] = "Module { base_url: 'second' }"
	second := capture_search(fs, '/app', [])!
	assert first.paths == ['/app/first']
	assert second.paths == ['/app/second']
	fs.contents['/app/v.mod'] = "Module { base_url: 'v.mod' }"
	if _ := capture_search(fs, '/app', []) {
		assert false
	}
	fs.contents['/app/v.mod'] = 'Module {}'
	if _ := capture_search(fs, '/app', ['/app/v.mod']) {
		assert false
	}
}

fn test_empty_and_trivia_only_manifests_stop_parent_lookup() {
	listing := {
		'/':                  ['app']
		'/app':               ['v.mod', 'nested']
		'/app/nested':        ['v.mod', 'source']
		'/app/nested/source': []string{}
	}
	for content in ['', '\n\t ', '// project boundary\n', '/* boundary */'] {
		contents := {
			'/app/v.mod':        'invalid parent'
			'/app/nested/v.mod': content
		}
		fs := Memory{ directories: listing, contents: contents }
		search := capture_search(fs, '/app/nested/source', [])!
		assert search.root == '/app/nested'
		assert search.paths == ['/app/nested']
	}
}

fn capture_search(fs FileSystem, directory string, roots []string) !&Loader {
	config := BuildConfig.from_platform('linux', 'amd64')!
	input := Discovery.new(fs, config, roots)!
	mut capture := Capture.open(input, SourceInputs{})!
	return capture.loader(capture.listing(directory)!)
}

fn test_manifest_normalization_preserves_words_and_field_separators() {
	forms := [
		"Module { base_url : 'source' }",
		"Module /* gap */ { base_url /* gap */ : 'source' }",
		"Module { base_url:\n'source' }",
	]
	for source in forms {
		assert Package.parse_manifest(source)!.base_url == 'source'
	}
	if _ := Package.parse_manifest('Mod/* gap */ule {}') {
		assert false
	}
}
