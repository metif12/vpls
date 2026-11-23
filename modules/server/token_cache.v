module server

import modules.lsp { TokenData }
import modules.vfs { FileId }
import modules.rpc { Payload }
import modules.storage { CacheEntry }

struct TokenReport {
	key       FileId
	revision  u64
	result_id ?string
	data      TokenData
}

fn (r TokenReport) update(previous TokenReport, prior_id string) Payload {
	id := r.result_id or { return r.data.full(none) }
	if previous.result_id == ?string(prior_id) {
		return r.data.delta(id, previous.data)
	}
	return r.data.full(id)
}

fn (r &TokenReport) cache_cost() uint {
	id := r.result_id or { '' }
	payload := r.data.text.len + id.len + 2
	return uint(payload) + sizeof(CacheEntry[TokenReport])
}

struct ReportCache[K, T] {
mut:
	entries map[K]&storage.CacheEntry[T]
	cache   storage.Cache[T]
	budget  uint = 8 * 1024 * 1024
}

fn (mut c ReportCache[K, T]) remove(key K) {
	mut entry := c.entries[key] or { return }
	entry.remove()
	c.entries.delete(key)
}

fn (mut c ReportCache[K, T]) publish(value T) {
	c.remove(value.key)
	cost := value.cache_cost()
	if cost > c.budget { return }
	c.evict(cost)
	c.entries[value.key] = c.cache.insert(value)
}

fn (mut c ReportCache[K, T]) evict(cost uint) {
	for c.cache.cost + cost > c.budget {
		entry := c.cache.oldest or { break }
		c.remove(entry.value.key)
	}
}

type TokenReports = ReportCache[vfs.FileId, TokenReport]

struct TokenCache {
	TokenReports
mut:
	clock u64
}

fn (mut c TokenCache) store(file FileId, revision u64,
	data TokenData) TokenReport {
	c.clock++
	report := TokenReport{file, revision, c.clock.str(), data}
	c.publish(report)
	return report
}

fn (mut c TokenCache) current(file FileId, revision u64) ?TokenReport {
	mut entry := c.entries[file] or { return none }
	if entry.value.revision != revision {
		return none
	}
	entry.touch()
	return entry.value
}
