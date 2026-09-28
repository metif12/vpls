module typebindingmodel

import modules.resolve { Entries, TypeBindings }

pub fn assert_equal(actual &TypeBindings, expected &TypeBindings) {
	assert actual.context == expected.context
	assert actual.references == expected.references
	assert_entries(actual.builtins, expected.builtins)
	assert_entries(actual.parameters, expected.parameters)
	assert_entries(actual.names, expected.names)
	assert_entries(actual.deferred, expected.deferred)
}

pub fn assert_entries[T](actual Entries[T], expected Entries[T]) {
	assert actual.len() == expected.len()
	for slot in 0 .. actual.len() {
		equal := actual[slot] == expected[slot]
		assert equal, 'entry ${slot} differs'
	}
}
