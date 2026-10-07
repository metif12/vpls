module vfs

import modules.text { Edit, Encoding, Snapshot }

pub type FileId = int

struct Document {
	version i32
	text    &Snapshot
}

struct Entry {
	uri string
mut:
	disk    ?&Snapshot
	overlay ?Document
}

@[noinit]
pub struct View {
pub:
	id       FileId @[required]
	uri      string @[required]
	revision u64    @[required]
	version  ?i32
	text     &Snapshot @[required]
}

@[heap; noinit]
pub struct Store {
mut:
	ids      map[string]FileId
	files    []Entry
	revision u64
}

pub fn Store.new() &Store {
	return &Store{}
}

pub fn (s &Store) id(uri string) ?FileId {
	return s.ids[uri] or { return none }
}

pub fn (s &Store) view(id FileId) !View {
	index := int(id)
	if index < 0 || index >= s.files.len {
		return error('unknown file id')
	}
	entry := s.files[index]
	if document := entry.overlay {
		return View{id, entry.uri, s.revision, document.version, document.text}
	}
	snapshot := entry.disk or { return error('file has no content') }
	return View{id, entry.uri, s.revision, none, snapshot}
}

pub fn (s &Store) open_files() []FileId {
	mut ids := []FileId{}
	for index, entry in s.files {
		_ := entry.overlay or { continue }
		ids << FileId(index)
	}
	return ids
}

pub fn (mut s Store) open(uri string, version i32, content string) !FileId {
	if uri.len == 0 {
		return error('empty document URI')
	}
	opened := if id := s.id(uri) {
		s.files[int(id)].overlay != none
	} else {
		false
	}
	if opened {
		return error('document is already open')
	}
	snapshot := Snapshot.new(content)!
	id := s.intern(uri)
	s.files[int(id)].overlay = Document{version, snapshot}
	s.revision++
	return id
}

pub fn (mut s Store) change(uri string, version i32, edits []Edit,
	encoding Encoding) ! {
	id := s.id(uri) or { return error('unknown document') }
	document := s.files[int(id)].overlay or {
		return error('document is not open')
	}
	if version <= document.version {
		return error('document version must increase')
	}
	updated := document.text.apply(edits, encoding)!
	s.files[int(id)].overlay = Document{version, updated}
	s.revision++
}

pub fn (mut s Store) close(uri string) ! {
	id := s.id(uri) or { return error('unknown document') }
	if s.files[int(id)].overlay == none {
		return error('document is not open')
	}
	s.files[int(id)].overlay = none
	s.revision++
}

pub fn (mut s Store) set_disk(uri string, content string) !FileId {
	if uri.len == 0 {
		return error('empty document URI')
	}
	if id := s.matching_disk(uri, content) {
		return id
	}
	snapshot := Snapshot.new(content)!
	id := s.intern(uri)
	s.files[int(id)].disk = snapshot
	s.revision++
	return id
}

pub fn (mut s Store) remove_disk(uri string) {
	id := s.id(uri) or { return }
	if s.files[int(id)].disk == none {
		return
	}
	s.files[int(id)].disk = none
	s.revision++
}

fn (mut s Store) intern(uri string) FileId {
	if id := s.id(uri) {
		return id
	}
	id := FileId(s.files.len)
	s.ids[uri] = id
	s.files << Entry{ uri: uri }
	return id
}

fn (s &Store) matching_disk(uri string, content string) ?FileId {
	id := s.id(uri) or { return none }
	previous := s.files[int(id)].disk or { return none }
	if previous.content != content {
		return none
	}
	return id
}
