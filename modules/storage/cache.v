module storage

@[heap]
pub struct Cache[T] {
pub mut:
	oldest ?&storage.CacheEntry[T]
	latest ?&storage.CacheEntry[T]
	cost   uint
}

pub fn (mut c Cache[T]) insert(value T) &CacheEntry[T] {
	mut entry := &CacheEntry[T]{ owner: c, value: value }
	entry.changed()
	c.link(mut entry)
	return entry
}

fn (mut c Cache[T]) link(mut entry CacheEntry[T]) {
	entry.previous = c.latest
	if mut previous := c.latest {
		previous.next = &entry
	}
	if c.oldest == none {
		c.oldest = &entry
	}
	c.latest = &entry
}

fn (mut c Cache[T]) unlink(mut entry CacheEntry[T]) {
	if mut previous := entry.previous {
		previous.next = entry.next
	} else {
		c.oldest = entry.next
	}
	if mut next := entry.next {
		next.previous = entry.previous
	} else {
		c.latest = entry.previous
	}
	entry.previous = none
	entry.next = none
}

enum EntryState {
	linked
	pinned
	removed
}

@[heap; noinit]
pub struct CacheEntry[T] {
	owner &Cache[T]
mut:
	previous ?&storage.CacheEntry[T]
	next     ?&storage.CacheEntry[T]
	state    EntryState
	cost     uint
pub mut:
	value T
}

pub fn (mut e CacheEntry[T]) changed() {
	if e.state == .removed { return }
	mut cache := e.owner
	cost := e.value.cache_cost()
	if e.state == .linked { cache.cost = cache.cost - e.cost + cost }
	e.cost = cost
}

pub fn (mut e CacheEntry[T]) pin(pinned bool) {
	state := if pinned { EntryState.pinned } else { .linked }
	if e.state in [state, .removed] { return }
	mut cache := e.owner
	if pinned {
		cache.cost -= e.cost
		cache.unlink(mut e)
	} else {
		cache.cost += e.cost
		cache.link(mut e)
	}
	e.state = state
}

pub fn (mut e CacheEntry[T]) remove() {
	mut owner := e.owner
	if e.state == .linked {
		owner.unlink(mut e)
		owner.cost -= e.cost
	}
	e.state = .removed
}

pub fn (mut e CacheEntry[T]) touch() {
	if e.state != .linked || e.next == none { return }
	mut owner := e.owner
	owner.unlink(mut e)
	owner.link(mut e)
}
