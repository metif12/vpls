module storage

pub enum Retention {
	evictable
	pinned
}

@[heap]
pub struct Cache[T] {
pub mut:
	oldest ?&storage.CacheEntry[T]
	latest ?&storage.CacheEntry[T]
	cost   uint
}

pub fn (mut c Cache[T]) insert(value T, policy Retention) &CacheEntry[T] {
	mut entry := &CacheEntry[T]{ owner: c, value: value }
	entry.retain(policy)
	return entry
}

pub fn (c &Cache[T]) excess(limit uint) ?&CacheEntry[T] {
	if c.cost <= limit { return none }
	recent := c.latest?
	return if limit > 0 && recent.cost > limit { recent } else { c.oldest }
}

pub fn (c &Cache[T]) cutoff[U](limit uint, state &U) ?&CacheEntry[T] {
	mut total := u64(0)
	mut largest := uint(0)
	mut cursor := c.latest
	for cursor != none {
		extra := cursor.value.overhead(state) or { return cursor }
		if cursor.cost > largest { largest = cursor.cost }
		total += u64(cursor.cost) + extra
		spent := total - largest
		if cursor.next != none && spent > limit { return cursor }
		cursor = cursor.previous
	}
	return none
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

@[heap; noinit]
pub struct CacheEntry[T] {
	owner &Cache[T]
mut:
	previous ?&storage.CacheEntry[T]
	next     ?&storage.CacheEntry[T]
	policy   ?Retention = Retention.pinned
	cost     uint
pub mut:
	value T
}

pub fn (mut e CacheEntry[T]) changed() {
	if e.policy != ?Retention(.evictable) { return }
	mut cache := e.owner
	cost := e.value.cache_cost()
	cache.cost = cache.cost - e.cost + cost
	e.cost = cost
}

pub fn (mut e CacheEntry[T]) retain(policy Retention) {
	current := e.policy or { return }
	if current == policy { return }
	mut cache := e.owner
	if policy == .pinned {
		cache.cost -= e.cost
		cache.unlink(mut e)
	} else {
		e.cost = e.value.cache_cost()
		cache.cost += e.cost
		cache.link(mut e)
	}
	e.policy = policy
}

pub fn (mut e CacheEntry[T]) remove() {
	e.retain(.pinned)
	e.policy = none
}

pub fn (mut e CacheEntry[T]) touch() {
	if e.policy != ?Retention(.evictable) || e.next == none { return }
	mut owner := e.owner
	owner.unlink(mut e)
	owner.link(mut e)
}
