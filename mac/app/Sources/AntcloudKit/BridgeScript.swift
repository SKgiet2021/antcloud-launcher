import Foundation

/// The JavaScript bridge injected into the page at document start, ported
/// from the WebView2 reference (`window.chrome.webview`) to
/// `window.webkit.messageHandlers.nova`.
public enum BridgeScript {
    public static let messageHandlerName = "nova"

    public static let injection = """
    (function () {
      if (window.nova) return;
      const pending = new Map();
      const handlers = new Map();
      // Every load of the page counts from its own start, so a late answer to a
      // call from before a reload can never settle one of the new page's calls.
      let nextId = Date.now() * 1000;
      // Half a character, left where a text was cut, cannot be read as JSON.
      const whole = (key, value) => (typeof value === 'string' ? value.toWellFormed() : value);

      window.__novaReceive = function (message) {
        if (!message || typeof message !== 'object') return;
        if (message.__nova_response) {
          const entry = pending.get(message.id);
          if (!entry) return;
          pending.delete(message.id);
          if (message.error) entry.reject(new Error(String(message.error)));
          else entry.resolve(message.result);
          return;
        }
        if (message.__nova_event) {
          const list = handlers.get(message.event);
          if (!list) return;
          for (const handler of list.slice()) {
            try { handler(message.payload); } catch (error) { console.error(error); }
          }
        }
      };

      window.nova = {
        invoke(method, payload) {
          return new Promise((resolve, reject) => {
            const bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.nova;
            if (!bridge) {
              reject(new Error('offline'));
              return;
            }
            const id = nextId++;
            pending.set(id, { resolve, reject });
            try {
              // As text, because an object with a date or NaN in it does not arrive.
              bridge.postMessage(JSON.stringify({ __nova_call: true, id, method, payload }, whole));
            } catch (error) {
              pending.delete(id);
              reject(error);
            }
          });
        },
        on(event, handler) {
          const list = handlers.get(event) || [];
          list.push(handler);
          handlers.set(event, list);
          return () => {
            const current = handlers.get(event) || [];
            handlers.set(event, current.filter((h) => h !== handler));
          };
        }
      };
    })();
    """

    /// A JSON string literal that is safe to embed inside JavaScript source.
    public static func jsonLiteral(_ string: String) -> String {
        guard let data = try? JSONEncoder().encode(string),
              var literal = String(data: data, encoding: .utf8)
        else {
            return "\"\""
        }
        literal = literal
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return literal
    }

    /// JavaScript that delivers a native message to the page. The JSON is
    /// passed as a safely escaped string literal and parsed in the page.
    public static func receiveJavaScript(json: String) -> String {
        "window.__novaReceive(JSON.parse(\(jsonLiteral(json))));"
    }
}
