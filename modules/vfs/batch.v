module vfs

import modules.text { Snapshot }

struct DiskUpdate {
	uri  string
	text ?&Snapshot
}

pub fn (mut s Store) update_disk(contents map[string]string,
	removed []string) ! {
	if '' in contents {
		return error('empty document URI')
	}
	mut updates := []DiskUpdate{cap: contents.len + removed.len}
	mut seen := map[string]bool{}
	for uri in removed {
		seen[uri] = true
		id := s.id(uri) or { continue }
		if s.files[int(id)].disk == none {
			continue
		}
		updates << DiskUpdate{uri, none}
	}
	conflict := removed.any(it in contents) || '' in seen
	if conflict || seen.len != removed.len {
		return error('invalid or conflicting disk removal')
	}
	for uri, content in contents {
		if s.matching_disk(uri, content) != none {
			continue
		}
		snapshot := Snapshot.new(content)!
		updates << DiskUpdate{uri, snapshot}
	}
	if updates.len == 0 {
		return
	}
	for update in updates {
		id := s.intern(update.uri)
		s.files[int(id)].disk = update.text
	}
	s.revision++
}
