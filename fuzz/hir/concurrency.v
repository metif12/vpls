module main

import rand

fn (mut s BodySample) selection() ! {
	names := ['seed', 'a', 'err', 'p', '_']
	name := names[rand.intn(names.len)!]
	s.content += 'select {\n'
	start := s.content.len
	s.content += '${name} := <-channel('
	s.use(name)
	s.content += ') '
	s.open()
	s.define(name, start)
	s.use(name)
	s.content += '\n'
	s.expression(true)!
	s.assembly()!
	s.close()
	s.use(name)
	s.content += ' = <-channel('
	s.use(name)
	s.content += ') '
	s.open()
	s.use(name)
	s.content += '\n'
	s.close()
	s.content += 'output <- '
	s.use(name)
	s.content += ' '
	s.open()
	s.use(name)
	s.content += '\n'
	s.close()
	s.content += 'else '
	s.open()
	s.use(name)
	s.content += '\n'
	s.close()
	s.content += '}\n'
}

fn (mut s BodySample) locked() ! {
	s.content += 'lock '
	s.use('seed')
	s.content += '; rlock '
	s.use('err')
	s.content += ' '
	s.open()
	s.expression(true)!
	s.closure(0)!
	s.close()
}

fn (mut s BodySample) assembly() ! {
	s.content += 'asm amd64 {\n'
	s.machine_name('seed')
	s.content += ':\n mov '
	s.machine_name('seed')
	s.content += ', '
	s.machine_name('err')
	s.content += '\n; "=r" ('
	s.use('seed')
	s.content += ') as '
	s.machine_name('err')
	s.content += '\n; "r" ('
	s.use('err')
	s.content += ') as '
	s.machine_name('seed')
	s.content += '\n"r" ('
	s.lambda()!
	s.content += ')\n; '
	s.machine_name('seed')
	s.content += '\n; '
	s.machine_name('err')
	s.content += '\n}\n'
}

fn (mut s BodySample) machine_name(name string) {
	s.expected[s.content.len] = -1
	s.content += name
}
