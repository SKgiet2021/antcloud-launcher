/* jsdom lacks a few browser APIs the UI touches on mount. */

if (!window.matchMedia) {
  Object.defineProperty(window, "matchMedia", {
    writable: true,
    value: (query: string) => ({
      matches: false,
      media: query,
      onchange: null,
      addListener: () => {},
      removeListener: () => {},
      addEventListener: () => {},
      removeEventListener: () => {},
      dispatchEvent: () => false,
    }),
  });
}

if (!("scrollTo" in window)) {
  (window as unknown as { scrollTo: () => void }).scrollTo = () => {};
}

/* jsdom has no layout engine — stub the observers the UI observes with. */
class StubRO {
  observe(): void {}
  unobserve(): void {}
  disconnect(): void {}
  takeRecords(): ResizeObserverEntry[] {
    return [];
  }
}
if (!("ResizeObserver" in globalThis)) {
  (globalThis as unknown as { ResizeObserver: unknown }).ResizeObserver = StubRO;
}
if (!("IntersectionObserver" in globalThis)) {
  class StubIO {
    observe(): void {}
    unobserve(): void {}
    disconnect(): void {}
    takeRecords(): IntersectionObserverEntry[] {
      return [];
    }
  }
  (globalThis as unknown as { IntersectionObserver: unknown }).IntersectionObserver = StubIO;
}

globalThis.IS_REACT_ACT_ENVIRONMENT = true;
