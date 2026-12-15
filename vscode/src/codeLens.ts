import { basename } from 'node:path'
import {
  commands,
  Disposable,
  ProcessExecution,
  Task,
  TaskScope,
  tasks,
  type WorkspaceFolder,
  workspace
} from 'vscode'
import {
  ExecuteCommandRequest,
  type LanguageClient,
  type Location,
  type OptionalVersionedTextDocumentIdentifier,
  type Position
} from 'vscode-languageclient/node'

export const lensCommands = {
  runnableCommand: 'v.run',
  debugCommand: 'v.debug',
  showReferencesCommand: 'v.showLocations'
}

interface LensLocations {
  uri: string
  position: Position
  locations: Location[]
}

interface RunnableAnchor {
  uri: string
  revision: number
  offset: number
}

interface RunPlan {
  cwd: string
  args: string[]
  textDocument: OptionalVersionedTextDocumentIdentifier
}

export interface Runnable {
  compiler: string
  cwd: string
  args: string[]
  name: string
  folder?: WorkspaceFolder
}

function run({ compiler, args, cwd, name, folder }: Runnable) {
  const execution = new ProcessExecution(compiler, args, { cwd })
  const definition = { type: 'v', compiler, args, cwd }
  const scope = folder ?? TaskScope.Workspace
  const task = new Task(definition, scope, name, 'V', execution)
  return tasks.executeTask(task)
}

export function registerCodeLenses(
  client: LanguageClient,
  compiler: string,
  debug: (target: Runnable) => Promise<void>
) {
  const convert = client.protocol2CodeConverter
  const show = async (target: LensLocations) => {
    const locations = await convert.asReferences(target.locations)
    return commands.executeCommand(
      'editor.action.showReferences',
      convert.asUri(target.uri),
      convert.asPosition(target.position),
      locations
    )
  }

  const launch = async (
    anchor: RunnableAnchor,
    execute: (target: Runnable) => Thenable<unknown>
  ) => {
    if (!compiler) throw new Error('Set v.compiler.path to run or debug V code')
    const uri = convert.asUri(anchor.uri)
    const key = uri.toString()
    const document = workspace.textDocuments.find(d => d.uri.toString() === key)
    if (document?.isDirty && !(await document.save())) return

    const params = { command: 'vpls.resolveRunnable', arguments: [anchor] }
    const plan = await client.sendRequest<RunPlan>(
      ExecuteCommandRequest.method,
      params
    )
    const stale = document && document.version !== plan.textDocument.version
    if (document?.isClosed || document?.isDirty || stale) {
      throw new Error('The V source changed. Select the updated CodeLens.')
    }

    const { cwd, args } = plan
    const name = (args[0] === '-run-only' && args[1]) || basename(cwd)
    const folder = workspace.getWorkspaceFolder(uri)
    await execute({ compiler, args, cwd, name, folder })
  }

  return Disposable.from(
    commands.registerCommand(lensCommands.showReferencesCommand, show),
    commands.registerCommand(lensCommands.runnableCommand, anchor =>
      launch(anchor, run)
    ),
    commands.registerCommand(lensCommands.debugCommand, anchor =>
      launch(anchor, debug)
    )
  )
}
