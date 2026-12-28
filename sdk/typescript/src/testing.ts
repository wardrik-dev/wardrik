import type { StandardSchemaWithJSON } from "@modelcontextprotocol/server";
import { buildContext, readExecute, runTool, type ToolCallFields, type ToolDefinition, type ToolOutcome } from "./worker.ts";

export type { ToolCallFields, ToolOutcome } from "./worker.ts";

/** Options for `callTool`. */
export interface CallToolOptions {
  /** Runs the call as it runs after a person approves its `confirm`. Defaults to `false`. */
  confirmed?: boolean | undefined;
  /**
   * What Wardrik would set on the call, such as `user` and `metadata`. For an app policy, `name` is
   * the name of the call that it decides.
   */
  context?: ToolCallFields | undefined;
  signal?: AbortSignal | undefined;
}

/**
 * Calls a tool through a worker's steps, without a server, and resolves to what the call came to. It checks
 * `args` against the tool's `input`, then runs the tool's `before` functions and `execute`.
 *
 * ```ts
 * import { callTool } from "@wardrik/sdk/testing";
 *
 * assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 600 }), {
 *   status: "confirm",
 *   message: "Refund $600 on A1?",
 *   labels: [],
 * });
 * assert.equal((await callTool(refund, { orderId: "A1", amount: 600 }, { confirmed: true })).status, "ok");
 * ```
 *
 * Arguments that don't fit `input` resolve to a `failed` outcome, with the problems as its `error`.
 */
export async function callTool<Input extends StandardSchemaWithJSON>(
  tool: ToolDefinition<Input>,
  args: StandardSchemaWithJSON.InferInput<Input>,
  options: CallToolOptions = {},
): Promise<ToolOutcome> {
  readExecute(tool);
  const checked = await tool.input["~standard"].validate(args);
  if (checked.issues)
    return { status: "failed", error: checked.issues.map((issue) => issue.message).join("\n"), labels: [] };

  const fields = { id: "call_test", name: tool.name, ...options.context };
  const signal = options.signal ?? new AbortController().signal;
  const built = buildContext({ ...fields, confirmed: options.confirmed ?? false, signal });
  return runTool(tool, checked.value, built);
}
