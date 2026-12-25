import type { NovaBridge } from "@/bridge/types";

/* ————————————————————————————————————————————————————————————————————————————
   FakeBridge — a hand-rolled NovaBridge for tests: records every invoke,
   lets a test push host events, and answers with canned or honest-empty
   payloads. This is "the Windows host" from the UI's point of view.
   ———————————————————————————————————————————————————————————————————————————— */

export class FakeBridge implements NovaBridge {
  invokes: Array<{ method: string; payload?: unknown }> = [];
  private handlers = new Map<string, Set<(payload: unknown) => void>>();
  /** Per-method canned responses; unset methods fall through to defaults. */
  responses = new Map<string, unknown>();
  /** Methods that should reject (simulating host errors). */
  failures = new Map<string, Error>();

  async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    this.invokes.push({ method, payload });
    const fail = this.failures.get(method);
    if (fail) throw fail;
    if (this.responses.has(method)) return structuredClone(this.responses.get(method)) as T;
    switch (method) {
      case "environment.get":
      case "environment.recheck":
        return { machine: null, caps: null, client: null } as T; // unknown host
      case "history.list":
        return [] as T;
      case "logs.tail":
        return [] as T;
      case "diagnostics.get":
        return {} as T;
      default:
        return { ok: true } as T;
    }
  }

  on(event: string, handler: (payload: unknown) => void): () => void {
    let set = this.handlers.get(event);
    if (!set) {
      set = new Set();
      this.handlers.set(event, set);
    }
    set.add(handler);
    return () => set!.delete(handler);
  }

  emit(event: string, payload: unknown): void {
    this.handlers.get(event)?.forEach((h) => h(payload));
  }

  invoked(method: string): Array<{ method: string; payload?: unknown }> {
    return this.invokes.filter((i) => i.method === method);
  }

  lastPayload<T = unknown>(method: string): T | undefined {
    const list = this.invoked(method);
    return list.length ? (list[list.length - 1].payload as T) : undefined;
  }
}
