import { commands, type ExtensionContext, window, workspace } from 'vscode'
import { Client } from './client'
import { NativeDebugger } from './debugger'
import { Server } from './server'

const restartSettings = ['v.server.path', 'v.compiler.path', 'v.codeLens']

let shutdown: (() => Promise<unknown>) | undefined

export function deactivate() {
  return shutdown?.()
}

export async function activate(context: ExtensionContext) {
  const output = window.createOutputChannel('V', { log: true })
  const lldb = new NativeDebugger(message => output.warn(message))
  const server = new Server(
    () => new Client(output, target => lldb.launch(target))
  )
  shutdown = () => Promise.all([server.dispose(), lldb.dispose()])

  const restart = () =>
    server.restart().catch(error => {
      output.error(error instanceof Error ? error.message : String(error))
      output.show(true)
    })

  context.subscriptions.push(
    output,
    commands.registerCommand('v.restartServer', restart),
    commands.registerCommand('v.showOutput', () => output.show(true)),
    workspace.onDidChangeConfiguration(event => {
      const changed = restartSettings.some(key =>
        event.affectsConfiguration(key)
      )
      if (changed) void restart()
    })
  )

  await restart()
}
