module resolve

fn test_readonly_entries_have_independent_iterators_and_valid_empty_state() {
	mut empty := EntryIterator[int]{}
	assert empty.next() == none
	entries := Entries.from([2, 3, 5])
	mut first := entries.iter()
	mut second := entries.iter()
	for expected in [2, 3, 5] {
		assert first.next()? == expected
	}
	assert first.next() == none
	assert second.next()? == 2
	assert entries.len() == 3
	assert entries[2] == 5
}
