module analysis

import modules.project { ExportPaths }
import modules.sequence { SortedStrings }

fn test_bulk_removal_preserves_shared_exports_and_their_slots() {
	mut index := Exports{}
	shared := ExportSite{ name: 'Shared' }
	retired := ExportSite{ name: 'Retired' }
	survivor := ExportFile{ uri: 'keep', sites: [retired, shared, shared] }
	index.include(survivor)
	index.include(ExportFile{ uri: 'one', sites: [shared, retired] })
	index.include(ExportFile{ uri: 'two', sites: [shared] })
	index.order.load_keys(index.names)
	index.retain(SortedStrings(['keep']))
	index.remove('one')
	keep := index.files.get('keep')?
	expected := [ExportLocation{keep, 1}, ExportLocation{keep, 2}]
	before := index.names['Shared']!
	assert before.sites == expected
	old := index.names['Retired']!
	assert old.sites == [ExportLocation{keep, 0}]
	assert index.order == ['Retired', 'Shared']
	index.include(ExportFile{ uri: 'keep', sites: [shared] })
	current := index.files.get('keep')?
	after := index.names['Shared']!
	assert after.sites == [ExportLocation{current, 0}]
	assert 'Retired' !in index.names
	assert index.order.len == 0
}

fn test_export_slots_follow_moved_sites_and_same_name_replacements() {
	mut index := Exports{}
	shared := ExportSite{ name: 'Shared' }
	index.include(ExportFile{ uri: 'first', sites: [shared, shared] })
	index.include(ExportFile{ uri: 'second', sites: [shared] })
	index.include(ExportFile{ uri: 'third', sites: [shared] })
	index.remove('first')
	moved := ExportSite{ name: 'Shared', at: 17 }
	index.include(ExportFile{ uri: 'third', sites: [moved], stamp: 'new' })
	index.remove('second')
	aliases := {
		'third': ['library']
	}
	paths := ExportPaths{aliases}
	matches := index.named('Shared', paths)
	assert matches.len == 1
	assert matches[0].at == 17
	assert matches[0].stamp == 'new'
	assert matches[0].uri == 'third'
	index.remove('third')
	assert index.names.len == 0
}
