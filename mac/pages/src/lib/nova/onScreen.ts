/** Calls back when the window can be seen again. Covered, minimised and hidden windows cannot. */
export function onShown(callback: () => void): () => void {
  const changed = () => {
    if (!document.hidden) callback();
  };
  document.addEventListener("visibilitychange", changed);
  return () => document.removeEventListener("visibilitychange", changed);
}

/** Like setInterval, but it rests while nobody can see the window, and runs at once when it is back. */
export function whileShown(callback: () => void, ms: number): () => void {
  let timer: ReturnType<typeof setInterval> | undefined;
  const sync = () => {
    clearInterval(timer);
    timer = document.hidden ? undefined : setInterval(callback, ms);
  };
  const changed = () => {
    sync();
    if (!document.hidden) callback();
  };
  sync();
  document.addEventListener("visibilitychange", changed);
  return () => {
    clearInterval(timer);
    document.removeEventListener("visibilitychange", changed);
  };
}
