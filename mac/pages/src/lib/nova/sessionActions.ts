import { failureText } from "@/lib/nova/failureText";
import { nova, toast } from "./useNova";
import { confirmActionDialog } from "./stopDialog";

let lifecycleInFlight: Promise<void> | null = null;

function machineFields(): Array<string | null> {
  const state = nova.state;
  return [
    state.plan?.vmId,
    state.vmIp,
    state.snapshot?.vmIp,
    state.snapshot?.onSince,
    state.machine?.ip,
  ].map((value) =>
    value == null || value === "" || value === "—" || value === "Unknown"
      ? null
      : String(value),
  );
}

/** A field that is still unknown means the same PC, not a different one. */
function sameMachine(before: Array<string | null>, after: Array<string | null>): boolean {
  return before.every((value, i) => value == null || after[i] == null || value === after[i]);
}

function machineOff(): boolean {
  const state = nova.state.snapshot?.state;
  return state === "Idle" || state === "Cooldown";
}

function startLifecycle(action: () => Promise<void>): Promise<void> {
  if (lifecycleInFlight) return lifecycleInFlight;
  const current = action().finally(() => {
    if (lifecycleInFlight === current) lifecycleInFlight = null;
  });
  lifecycleInFlight = current;
  return current;
}

/** A numbered place in the queue for a free PC. */
export function inQueue(queuePosition: number | null | undefined): boolean {
  return queuePosition != null && queuePosition > 0;
}

/** Before the PC is on there is nothing to save, only a start to call off. */
function stopQuestion() {
  const snapshot = nova.state.snapshot;
  const state = snapshot?.state;
  const queued = inQueue(snapshot?.queuePosition);
  if (state !== "Starting" && state !== "Booting") {
    return {
      title: "Stop your PC now?",
      body: "It shuts down and saves your disk. Save your open work first.",
      confirmLabel: "Stop PC",
    };
  }
  return {
    title: "Cancel this start?",
    body: state === "Starting" || queued ? "Your PC isn't on yet." : "Your PC is still starting. It shuts down again.",
    confirmLabel: "Cancel start",
    cancelLabel: "Keep going",
  };
}

/** `ask` overrules the setting that says whether to ask first. */
export function requestStop(options?: { ask?: boolean }): Promise<void> {
  return startLifecycle(async () => {
    if (options?.ask ?? nova.state.settings.confirmStop) {
      const machine = machineFields();
      const approved = await confirmActionDialog(stopQuestion());
      if (!approved) return;
      if (!sameMachine(machine, machineFields())) {
        toast.info("Your PC changed", "Nothing was stopped.");
        return;
      }
    }
    if (machineOff()) {
      toast.info("Your PC is off", "Nothing was stopped.");
      return;
    }
    const before = nova.state.snapshot?.state;
    const wasQueued = inQueue(nova.state.snapshot?.queuePosition);
    try {
      await nova.stop();
      // Only a start that was still waiting for a PC goes straight back to off.
      if (nova.state.snapshot?.state === "Idle") toast.ok("Stopped waiting");
      else {
        toast.ok(
          before === "Starting" || wasQueued ? "Start cancelled" : "Your PC is shutting down",
          "You can start it again in about 90 seconds.",
        );
      }
    } catch (error) {
      toast.error("Could not stop your PC", failureText(error));
    }
  });
}

const DISMISS_LIMIT_MS = 3000;

/** Dismisses a host error and resolves once it is gone, or when that takes too
 *  long: a click on Start must always lead somewhere. */
export function dismissErrorToIdle(): Promise<void> {
  const current = () => nova.state.snapshot?.state;
  if (current() !== "Error") return Promise.resolve();
  return new Promise((resolve) => {
    let settled = false;
    let off = () => {};
    const finish = () => {
      if (settled) return;
      settled = true;
      window.clearTimeout(limit);
      off();
      resolve();
    };
    const limit = window.setTimeout(finish, DISMISS_LIMIT_MS);
    const subscribe = (nova as { subscribe?: typeof nova.subscribe }).subscribe;
    if (typeof subscribe === "function") {
      off = subscribe.call(nova, () => {
        if (current() !== "Error") finish();
      });
    }
    nova.clearError();
    if (current() !== "Error") finish();
  });
}

let startWish = false;

/** Opens the start page to start the PC. It starts nothing without this call,
 *  so going back to it or reloading it never turns a PC on. */
export function goStart(nav: (to: string) => void): void {
  startWish = true;
  nav("/launch");
}

export function startWished(): boolean {
  return startWish;
}

export function forgetStartWish(): void {
  startWish = false;
}

let startAgain = false;

/** After "Start over": a new start follows once the old PC is gone. */
export function startAgainPending(): boolean {
  return startAgain;
}

/** Reads the wish and forgets it, so it can never start a second PC later. */
export function takeStartAgain(): boolean {
  const was = startAgain;
  startAgain = false;
  return was;
}

/** Give up on a start that hangs, and start again when the old PC is gone. */
export function requestStartOver(): Promise<void> {
  return startLifecycle(async () => {
    startAgain = true;
    try {
      await nova.stop();
    } catch (error) {
      startAgain = false;
      toast.error("Could not start over", failureText(error));
    }
  });
}

export function requestDisconnect(): Promise<void> {
  return startLifecycle(async () => {
    const warm = nova.state.snapshot.keepAliveEnabled;
    if (!warm && nova.state.settings.confirmStop) {
      const machine = machineFields();
      const approved = await confirmActionDialog({
        title: "Close the stream and stop your PC?",
        body: "It shuts down and saves your disk. Save your open work first.",
        confirmLabel: "Stop PC",
      });
      if (!approved) return;
      if (!sameMachine(machine, machineFields())) {
        toast.info("Your PC changed", "Nothing was closed.");
        return;
      }
    }
    try {
      await nova.disconnect();
      if (warm) {
        toast.info(
          "Stream closed, PC kept on",
          "Stop it from Home when you're done.",
        );
      } else {
        toast.info("Stream closed", "Your PC is shutting down.");
      }
    } catch (error) {
      toast.error("Could not end the session", failureText(error));
    }
  });
}
