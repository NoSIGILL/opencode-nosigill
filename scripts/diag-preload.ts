/**
 * CI-only diagnostics for the silent CLI-build death (r25-r30: bun exits 0
 * within milliseconds of the Bun.build call, no error output, no binary).
 * Loaded via `bun --preload scripts/diag-preload.ts`; patches Bun.build and
 * installs process hooks so ANY exit path leaves a trace.
 */
const t0 = Date.now()
const dt = () => `${Date.now() - t0}ms`

process.on("exit", (code) => {
  try {
    console.error(`[diag ${dt()}] exit code=${code}`)
  } catch {}
})
process.on("beforeExit", () => {
  console.error(`[diag ${dt()}] beforeExit`)
})
process.on("uncaughtException", (e) => {
  console.error(`[diag ${dt()}] uncaughtException:`, e)
  process.exit(3)
})
process.on("unhandledRejection", (e) => {
  console.error(`[diag ${dt()}] unhandledRejection:`, e)
})

const orig = Bun.build
;(Bun as any).build = async (...args: any[]) => {
  const opts = args[0] ?? {}
  console.error(
    `[diag ${dt()}] Bun.build CALL entrypoints=${JSON.stringify(opts.entrypoints)} ` +
      `compile=${opts.compile ? JSON.stringify(opts.compile) : "none"} bytecode=${opts.bytecode}`,
  )
  try {
    const r = await orig(...args)
    console.error(
      `[diag ${dt()}] Bun.build RETURNED success=${r.success} outputs=${r.outputs?.length} logs=${r.logs?.length}`,
    )
    if (!r.success) for (const l of r.logs.slice(0, 5)) console.error(`[diag] log: ${l}`)
    return r
  } catch (e) {
    console.error(`[diag ${dt()}] Bun.build THREW:`, e)
    throw e
  }
}
console.error(`[diag ${dt()}] preload installed`)
