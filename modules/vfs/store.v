module vfs

import modules.sequence { lower_bound }
import modules.text { Edit, EditBuffer, Encoding, Snapshot }

pub type FileId = int

pub struct UriAlias {
pub:
	canonical string @[required]
	editor    string @[required]
}

pub type OpenUri = UriAlias | string

@[heap]
struct Document {
mut:
	version i32
	buffer  EditBuffer
	uri     string
}

struct Entry {
	uri string
mut:
	indexed  bool
	disk     ?&Snapshot
	overlay  ?&Document
	changed  u64
	openness u64
	previous int = -1
	next     int = -1
}

fn (entry &Entry) matching_disk(content string) ?&Snapshot {
	disk := entry.disk?
	return if disk.content == content { disk } else { none }
}

fn (entry &Entry) overlay_snapshot(content string) !&Snapshot {
	overlay := entry.overlay or { return Snapshot.new(content) }
	buffer := overlay.buffer
	if buffer is &Snapshot && buffer.content == content {
		return buffer
	}
	return Snapshot.new(content)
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

pub fn (v View) with_text(snapshot &Snapshot) View {
	return View{ ...v, text: snapshot }
}

pub fn (v View) at_revision(revision u64) View {
	return View{ ...v, revision: revision }
}

@[heap]
pub struct Store {
mut:
	ids         map[string]int
	files       []Entry
	directories DirectoryIndex[int]
	disk_count  int
	base        int
	opened      []FileId
	revision    u64
	latest      int = -1
	cleared_at  u64
}

fn (s &Store) entry(id FileId) ?&Entry {
	index := int(id) - s.base
	if index < 0 || index >= s.files.len { return none }
	return &s.files[index]
}

pub fn (s &Store) id(uri string) ?FileId {
	slot := s.ids[uri] or { return none }
	return FileId(s.base + slot)
}

pub fn (s &Store) loaded(uri string) ?FileId {
	slot := s.ids[uri] or { return none }
	entry := &s.files[slot]
	if entry.disk == none && entry.overlay == none { return none }
	return FileId(s.base + slot)
}

pub fn (s &Store) view(id FileId) !View {
	entry := s.entry(id) or { return error('unknown file id') }
	if mut document := entry.overlay {
		snapshot := document.buffer.snapshot()
		return View{id, entry.uri, s.revision, document.version, snapshot}
	}
	snapshot := entry.disk or { return error('file has no content') }
	return View{id, entry.uri, s.revision, none, snapshot}
}

pub fn (s &Store) overlays() map[string]EditBuffer {
	mut texts := map[string]EditBuffer{}
	for id in s.opened {
		entry := &s.files[int(id) - s.base]
		document := entry.overlay or { continue }
		texts[entry.uri] = document.buffer
	}
	return texts
}

pub fn (s &Store) disk(id FileId) ?&Snapshot {
	return s.entry(id)?.disk
}

pub fn (s &Store) version(id FileId) !i32 {
	entry := s.entry(id) or { return error('unknown file id') }
	document := entry.overlay or {
		return error('document is not open')
	}
	return document.version
}

pub fn (s &Store) uri(id FileId) !string {
	entry := s.entry(id) or { return error('unknown file id') }
	return entry.uri
}

pub fn (s &Store) document_uri(id FileId) !string {
	entry := s.entry(id) or { return error('unknown file id') }
	return if doc := entry.overlay { doc.uri } else { entry.uri }
}

pub fn (s &Store) open_count() int {
	return s.opened.len
}

pub fn (s &Store) open_files() []FileId {
	return s.opened.clone()
}

pub fn (s &Store) open_uris() []string {
	return s.opened.map(s.files[int(it) - s.base].uri)
}

pub fn (s &Store) is_open(id FileId) bool {
	entry := s.entry(id) or { return false }
	return entry.overlay != none
}

pub fn (s &Store) visible_revision() u64 {
	if s.latest < 0 { return s.cleared_at }
	return s.files[s.latest].changed
}

pub fn (s &Store) changes(since u64) Changes {
	return Changes{s.revision, since >= s.cleared_at, s, since, s.latest}
}

pub fn (s &Store) current_at(id FileId, revision u64) bool {
	entry := s.entry(id) or { return false }
	return entry.changed <= revision && revision <= s.revision
}

pub fn (s &Store) open_state_changed_since(id FileId, revision u64) bool {
	entry := s.entry(id) or { return false }
	return entry.openness > revision
}

fn (mut s Store) record(index int, revision u64) {
	s.revision = revision
	mut entry := &s.files[index]
	entry.changed = revision
	if s.latest == index { return }
	before, after := entry.previous, entry.next
	if before >= 0 { s.files[before].next = after }
	if after >= 0 { s.files[after].previous = before }
	entry.previous = -1
	entry.next = s.latest
	if s.latest >= 0 { s.files[s.latest].previous = index }
	s.latest = index
}

pub fn (mut s Store) open(path OpenUri, version i32, content string) !FileId {
	origin := match path {
		string { UriAlias{path, path} }
		UriAlias { path }
	}
	uri := origin.canonical
	if uri == '' || origin.editor == '' { return error('empty document URI') }
	prior, input := s.input(uri)
	if input.overlay != none { return error('document is already open') }
	aliased := origin.editor != uri
	if aliased && origin.editor in s.ids {
		return error('document alias belongs to another input')
	}
	snapshot := input.matching_disk(content) or { Snapshot.new(content)! }
	slot := s.intern(uri, prior)
	id := FileId(s.base + slot)
	mut entry := &s.files[slot]
	entry.overlay = &Document{version, EditBuffer(snapshot), origin.editor}
	if aliased { s.ids[origin.editor] = slot }
	s.opened.insert(lower_bound(s.opened, id), id)
	s.record(slot, s.revision + 1)
	entry.openness = s.revision
	return id
}

pub fn (mut s Store) change(uri string, version i32, edits []Edit,
	encoding Encoding) ! {
	slot := s.ids[uri] or { return error('unknown document') }
	mut document := s.files[slot].overlay or {
		return error('document is not open')
	}
	if version <= document.version {
		return error('document version must increase')
	}
	updated := document.buffer.apply(edits, encoding)!
	document.buffer = updated
	document.version = version
	s.record(slot, s.revision + 1)
}

pub fn (mut s Store) close(uri string) !FileId {
	slot := s.ids[uri] or { return error('unknown document') }
	id := FileId(s.base + slot)
	mut entry := &s.files[slot]
	document := entry.overlay or { return error('document is not open') }
	if document.uri != entry.uri { s.ids.delete(document.uri) }
	entry.overlay = none
	s.opened.delete(lower_bound(s.opened, id))
	s.record(slot, s.revision + 1)
	entry.openness = s.revision
	return id
}

fn (mut s Store) replace_disk(slot int, snapshot ?&Snapshot, revision u64) {
	mut entry := &s.files[slot]
	if snapshot == none {
		if entry.disk == none { return }
		s.disk_count--
	} else if entry.disk == none {
		s.disk_count++
		if !entry.indexed {
			s.directories.append(entry.uri, slot)
			entry.indexed = true
		}
	}
	entry.disk = snapshot
	s.revision = revision
	if entry.overlay == none { s.record(slot, revision) }
}

pub fn (mut s Store) set_disk(uri string, content string) !FileId {
	if uri == '' { return error('empty document URI') }
	prior, entry := s.input(uri)
	if entry.matching_disk(content) != none { return FileId(s.base + prior) }
	snapshot := entry.overlay_snapshot(content)!
	slot := s.intern(uri, prior)
	s.replace_disk(slot, snapshot, s.revision + 1)
	return FileId(s.base + slot)
}

pub fn (mut s Store) retain_disk(scope ChangedUris) {
	if s.files.len == 0 { return }
	revision := s.revision + 1
	for dir in s.directories.drain(scope.directories) {
		for slot in dir.files {
			s.files[slot].indexed = false
			s.replace_disk(slot, none, revision)
		}
	}
	for uri in scope.files {
		slot := s.ids[uri] or { continue }
		if s.files[slot].uri != uri { continue }
		s.replace_disk(slot, none, revision)
	}
	if s.disk_count == 0 && s.opened.len == 0 { s = s.empty_at(revision) }
}

pub fn (mut s Store) remove_disk(uri string) {
	slot := s.ids[uri] or { return }
	s.replace_disk(slot, none, s.revision + 1)
}

fn (mut s Store) intern(uri string, prior int) int {
	if prior >= 0 { return prior }
	slot := s.files.len
	s.ids[uri] = slot
	s.files << Entry{ uri: uri }
	return slot
}

const missing_entry = Entry{}

fn (s &Store) input(uri string) (int, &Entry) {
	slot := s.ids[uri] or { return -1, &missing_entry }
	return slot, &s.files[slot]
}

pub fn (mut s Store) reset() {
	assert s.opened.len == 0
	s = s.empty_at(s.revision + 1)
}

fn (s &Store) empty_at(revision u64) Store {
	return Store{
		base:       s.base + s.files.len
		revision:   revision
		cleared_at: revision
	}
}

pub type DiskChanges = map[string]?string

struct DiskUpdate {
	slot int
	uri  string
	text ?&Snapshot
}

pub fn (mut s Store) update_disk(changes DiskChanges) ! {
	if '' in changes { return error('empty document URI') }
	mut updates := []DiskUpdate{}
	for uri, change in changes {
		slot, entry := s.input(uri)
		if change == none && entry.disk != none {
			updates << DiskUpdate{slot, uri, none}
		}
		content := change or { continue }
		if entry.matching_disk(content) != none { continue }
		updates << DiskUpdate{slot, uri, entry.overlay_snapshot(content)!}
	}
	revision := s.revision + 1
	for update in updates {
		slot := s.intern(update.uri, update.slot)
		s.replace_disk(slot, update.text, revision)
	}
}

pub struct Changes {
pub:
	revision u64
	complete bool
	store    &Store
	since    u64
mut:
	index int
}

pub fn (mut c Changes) next() ?FileId {
	if c.index < 0 { return none }
	entry := &c.store.files[c.index]
	if entry.changed <= c.since { return none }
	id := FileId(c.store.base + c.index)
	c.index = entry.next
	return id
}
