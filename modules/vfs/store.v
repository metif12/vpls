module vfs

import modules.sequence { partition_point }
import modules.text { Edit, EditBuffer, Encoding, Snapshot }

pub type FileId = int

@[heap]
struct Document {
mut:
	version i32
	buffer  EditBuffer
	alias   string
}

struct Entry {
	uri string
mut:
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
	ids        map[string]FileId
	files      []Entry
	base       int
	opened     OpenFiles
	revision   u64
	latest     int = -1
	cleared_at u64
}

fn (s &Store) entry(id FileId) ?&Entry {
	index := int(id) - s.base
	if index < 0 || index >= s.files.len { return none }
	return &s.files[index]
}

pub fn (s &Store) id(uri string) ?FileId {
	return s.ids[uri] or { return none }
}

pub fn (s &Store) loaded(uri string) ?FileId {
	id := s.id(uri)?
	entry := s.entry(id)?
	if entry.disk == none && entry.overlay == none { return none }
	return id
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
	if doc := entry.overlay {
		if doc.alias != '' { return doc.alias }
	}
	return entry.uri
}

pub fn (mut s Store) alias(uri string, id FileId) ! {
	canonical := s.uri(id)!
	if uri == canonical {
		return
	}
	if known := s.ids[uri] {
		if known != id {
			return error('document alias belongs to another input')
		}
	}
	mut document := s.files[int(id) - s.base].overlay or {
		return error('document is not open')
	}
	if document.alias != '' && document.alias != uri {
		return error('document already has an opened alias')
	}
	document.alias = uri.clone()
	s.ids[uri] = id
}

type OpenFiles = []FileId

fn (files OpenFiles) slot(id FileId) int {
	if files.len == 0 || files.last() < id { return files.len }
	return partition_point(files, id, fn (a FileId, b FileId) bool {
		return a < b
	})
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

fn (mut s Store) publish(id FileId) {
	s.revision++
	s.record(id)
}

fn (mut s Store) record(id FileId) {
	index := int(id) - s.base
	mut entry := &s.files[index]
	entry.changed = s.revision
	if s.latest == index {
		return
	}
	if entry.previous >= 0 {
		s.files[entry.previous].next = entry.next
	}
	if entry.next >= 0 {
		s.files[entry.next].previous = entry.previous
	}
	entry.previous = -1
	entry.next = s.latest
	if s.latest >= 0 {
		s.files[s.latest].previous = index
	}
	s.latest = index
}

pub fn (mut s Store) open(uri string, version i32, content string) !FileId {
	if uri.len == 0 {
		return error('empty document URI')
	}
	entry := s.input(uri)
	if entry.overlay != none { return error('document is already open') }
	snapshot := entry.matching_disk(content) or { Snapshot.new(content)! }
	id := s.intern(uri)
	buffer := EditBuffer(snapshot)
	s.files[int(id) - s.base].overlay = &Document{version, buffer, ''}
	s.opened.insert(s.opened.slot(id), id)
	s.publish(id)
	s.files[int(id) - s.base].openness = s.revision
	return id
}

pub fn (mut s Store) change(uri string, version i32, edits []Edit,
	encoding Encoding) ! {
	id := s.id(uri) or { return error('unknown document') }
	mut document := s.files[int(id) - s.base].overlay or {
		return error('document is not open')
	}
	if version <= document.version {
		return error('document version must increase')
	}
	updated := document.buffer.apply(edits, encoding)!
	document.buffer = updated
	document.version = version
	s.publish(id)
}

pub fn (mut s Store) close(uri string) !FileId {
	id := s.id(uri) or { return error('unknown document') }
	document := s.files[int(id) - s.base].overlay or {
		return error('document is not open')
	}
	if document.alias != '' {
		s.ids.delete(document.alias)
	}
	s.files[int(id) - s.base].overlay = none
	s.opened.delete(s.opened.slot(id))
	s.publish(id)
	s.files[int(id) - s.base].openness = s.revision
	return id
}

fn (mut s Store) replace_disk(id FileId, snapshot ?&Snapshot, revision u64) {
	mut entry := &s.files[int(id) - s.base]
	entry.disk = snapshot
	s.revision = revision
	if entry.overlay != none { return }
	s.record(id)
}

pub fn (mut s Store) set_disk(uri string, content string) !FileId {
	if uri.len == 0 { return error('empty document URI') }
	entry := s.input(uri)
	if entry.matching_disk(content) != none { return s.ids[uri] }
	snapshot := entry.overlay_snapshot(content)!
	id := s.intern(uri)
	s.replace_disk(id, snapshot, s.revision + 1)
	return id
}

pub fn (mut s Store) retain_disk[T](scope T) {
	if s.files.len == 0 { return }
	mut live := s.opened.len > 0
	if !live { live = s.files.any(it.disk != none && scope.includes(it.uri)) }
	if !live {
		s.reset()
		return
	}
	revision := s.revision + 1
	for slot in 0 .. s.files.len {
		entry := &s.files[slot]
		if entry.disk == none || scope.includes(entry.uri) { continue }
		s.replace_disk(FileId(s.base + slot), none, revision)
	}
}

pub fn (mut s Store) remove_disk(uri string) {
	id := s.id(uri) or { return }
	if s.files[int(id) - s.base].disk == none {
		return
	}
	s.replace_disk(id, none, s.revision + 1)
}

fn (mut s Store) intern(uri string) FileId {
	if id := s.id(uri) {
		return id
	}
	id := FileId(s.base + s.files.len)
	s.ids[uri] = id
	s.files << Entry{ uri: uri }
	return id
}

const missing_entry = Entry{}

fn (s &Store) input(uri string) &Entry {
	id := s.ids[uri] or { return &missing_entry }
	return &s.files[int(id) - s.base]
}

pub fn (mut s Store) reset() {
	assert s.opened.len == 0
	revision := s.revision + 1
	s = Store{
		base:       s.base + s.files.len
		revision:   revision
		cleared_at: revision
	}
}

pub type DiskChanges = map[string]?string

struct DiskUpdate {
	uri  string
	text ?&Snapshot
}

pub fn (mut s Store) update_disk(changes DiskChanges) ! {
	if '' in changes { return error('empty document URI') }
	mut updates := []DiskUpdate{}
	for uri, change in changes {
		entry := s.input(uri)
		if change == none && entry.disk != none {
			updates << DiskUpdate{uri, none}
		}
		content := change or { continue }
		if entry.matching_disk(content) != none { continue }
		updates << DiskUpdate{uri, entry.overlay_snapshot(content)!}
	}
	revision := s.revision + 1
	for update in updates {
		id := s.intern(update.uri)
		s.replace_disk(id, update.text, revision)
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
	if c.index < 0 {
		return none
	}
	entry := c.store.files[c.index]
	if entry.changed <= c.since {
		return none
	}
	id := FileId(c.store.base + c.index)
	c.index = entry.next
	return id
}
