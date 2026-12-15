await Bun.build({
  entrypoints: ['src/extension.ts'],
  outdir: 'dist',
  naming: '[name].cjs',
  target: 'node',
  format: 'cjs',
  external: ['vscode'],
  minify: true
})

await Bun.write('dist/LICENSE.txt', Bun.file('../LICENSE'))
