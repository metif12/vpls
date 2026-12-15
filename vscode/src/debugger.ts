import { execFile } from 'node:child_process'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { promisify } from 'node:util'
import { DebugAdapterExecutable, Disposable, debug, workspace } from 'vscode'
import type { Runnable } from './codeLens'

const compile = promisify(execFile)

export class NativeDebugger {
  private readonly builds = new AbortController()
  private readonly programs = new Set<string>()
  private readonly launches = new Set<Promise<void>>()

  constructor(private readonly warn: (message: string) => void) {}

  private readonly registrations = Disposable.from(
    debug.registerDebugAdapterDescriptorFactory('v', {
      createDebugAdapterDescriptor(session) {
        const scope = session.workspaceFolder?.uri
        const settings = workspace.getConfiguration('v', scope)
        const adapter = settings.get<string>('debugger.path') || 'lldb-dap'
        return new DebugAdapterExecutable(adapter)
      }
    }),
    debug.onDidTerminateDebugSession(session => {
      if (session.type !== 'v') return
      void this.release(session.configuration.program).catch(error => {
        this.warn(String(error))
      })
    })
  )

  launch(target: Runnable) {
    this.builds.signal.throwIfAborted()
    const launch = this.buildAndLaunch(target)
    this.launches.add(launch)
    return launch.finally(() => this.launches.delete(launch))
  }

  private async buildAndLaunch({
    compiler,
    cwd,
    args,
    name,
    folder
  }: Runnable) {
    const dir = await mkdtemp(join(tmpdir(), 'v-debug-'))
    const binary = process.platform === 'win32' ? 'program.exe' : 'program'
    const program = join(dir, binary)
    this.programs.add(program)
    const inputs = args[0] === 'run' ? args.slice(1) : args
    const flags = ['-g', '-skip-running', '-o', program, ...inputs]
    const signal = this.builds.signal
    let started = false
    try {
      await compile(compiler, flags, { cwd, signal })
      signal.throwIfAborted()
      const config = { type: 'v', request: 'launch', name, program, cwd }
      started = await debug.startDebugging(folder, config)
    } finally {
      if (!started) await this.release(program)
    }
  }

  private async release(program: string) {
    if (!this.programs.has(program)) return
    await rm(dirname(program), { recursive: true, force: true, maxRetries: 3 })
    this.programs.delete(program)
  }

  async dispose() {
    this.registrations.dispose()
    this.builds.abort()
    await Promise.allSettled(this.launches)
    await Promise.all(
      Array.from(this.programs, program => this.release(program))
    )
  }
}
