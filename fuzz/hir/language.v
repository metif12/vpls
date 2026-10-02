module main

import rand

fn (mut s BodySample) reflection() ! {
	names := ['seed', 'err', 'field', '_']
	name := names[rand.intn(names.len)!]
	s.content += '\$for '
	start := s.content.len
	s.content += '${name} in '
	s.use('seed')
	s.content += '.fields '
	s.open()
	s.define(name, start)
	s.use('err')
	s.content += '.\$('
	s.use(name)
	s.content += '.name)\n'
	s.closure(0)!
	s.query()
	s.content += '\$if '
	s.machine_name('seed')
	s.content += ' '
	s.open()
	s.expression(true)!
	s.close()
	s.content += '\$else '
	s.open()
	s.expression(false)!
	s.close()
	s.close()
	s.use(name)
	s.content += '\n'
}

fn (mut s BodySample) query() {
	s.content += 'sql '
	s.use('seed')
	s.content += ' {\ninsert '
	s.use('err')
	s.content += ' into Row\nselect '
	s.machine_name('err')
	s.content += ' from Row where '
	s.machine_name('seed')
	s.content += ' == '
	s.machine_name('err')
	s.content += '\nlimit '
	s.use('seed')
	s.content += ' offset '
	s.use('err')
	s.content += '\ndynamic update Row set '
	s.use('seed')
	s.content += '\nupdate Row set seed = '
	s.machine_name('err')
	s.content += '\n}\n'
}

fn (mut s RegionSample) enumeration(slot int) ! {
	constant := s.content.index('index =') or { panic('index') }
	count := rand.intn(8)! + 2
	mut names := []string{len: count, init: 'value${index}'}
	mut targets := []int{len: count, init: -1}
	names[0], targets[0] = 'index', constant
	s.content += 'enum Code${slot} {\n'
	for index, name in names {
		s.content += '${name} = '
		prior := rand.intn(index + 1)!
		s.use(names[prior], targets[prior])
		s.content += ' + '
		s.use('index', constant)
		s.content += '\n'
	}
	s.content += '}\n'
}
