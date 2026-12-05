module storage

@[heap]
pub struct Cache[T] {
pub mut:
	oldest ?&storage.CacheEntry[T]
	latest ?&storage.CacheEntry[T]
	cost   uint
}

@[params]
pub struct Retention {
pub:
	pinned bool
}

pub fn (mut c Cache[T]) insert(value T, retention Retention) &CacheEntry[T] {
	mut entry := &CacheEntry[T]{ owner: c, value: value, state: .pinned }
	entry.pin(retention.pinned)
	return entry
}

pub fn (c &Cache[T]) excess(limit uint) ?&CacheEntry[T] {
	if c.cost <= limit { return none }
	recent := c.latest?
	return if limit > 0 && recent.cost > limit { recent } else { c.oldest }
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
	if e.state != .linked { return }
	mut cache := e.owner
	cost := e.value.cache_cost()
	cache.cost = cache.cost - e.cost + cost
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
		e.cost = e.value.cache_cost()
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
