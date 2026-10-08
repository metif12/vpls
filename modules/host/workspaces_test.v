module host

fn test_workspace_uri_conversion_preserves_escaped_paths() {
	cases := {
		'file:///tmp/a%20b':              '/tmp/a b'
		'file://localhost/tmp/%E4%B8%AD': '/tmp/中'
		'file:///tmp/a%23b%25':           '/tmp/a#b%'
	}
	for uri, path in cases {
		assert Workspaces.path(uri)! == path
	}
}

fn test_workspace_uri_rejects_remote_relative_and_invalid_paths() {
	cases := [
		'untitled:workspace',
		'https://host/project',
		'file://remote/project',
		'file:relative',
		'file:///tmp/%00',
		'file:///tmp/%zz',
		'file:///tmp?query=1',
		'file:///tmp#fragment',
	]
	for uri in cases {
		if _ := Workspaces.path(uri) {
			assert false, uri
		}
	}
}
