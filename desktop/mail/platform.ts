// This context runs only the bundled mail code. Message HTML lives in a separate WKWebView.
declare function nativeCall(op: string, data: string): string;
declare function nativeRequest(id: number, op: string, data: string): void;

function encode(input: unknown) {
  return JSON.stringify(input, (_, value) =>
    value instanceof Uint8Array ? { base64: binary64(value) } : value,
  );
}
function binary64(bytes: Uint8Array) {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 16384)
    binary += String.fromCharCode(...bytes.subarray(i, i + 16384));
  return btoa(binary);
}
function bytes(encoded: string) {
  return Uint8Array.from(atob(encoded), (c) => c.charCodeAt(0));
}
export function call<T>(op: string, input: unknown): T {
  const reply = JSON.parse(nativeCall(op, encode(input)), (_, value) =>
    value?.base64 !== undefined ? bytes(value.base64) : value,
  );
  if (reply.error) throw Error(reply.error);
  return reply.value;
}
let sequence = 0;
const pending = new Map<number, (error: string, value: string) => void>();
function request(op: string, input: unknown) {
  return new Promise<string>((resolve, reject) => {
    const id = ++sequence;
    pending.set(id, (error, value) => (error ? reject(Error(error)) : resolve(value)));
    nativeRequest(id, op, encode(input));
  });
}

class Headers {
  values: Record<string, string> = {};
  constructor(values: Record<string, string> = {}) {
    for (const [name, value] of Object.entries(values)) this.set(name, value);
  }
  set(name: string, value: string) {
    this.values[name.toLowerCase()] = value;
  }
  get(name: string) {
    return this.values[name.toLowerCase()] ?? null;
  }
}
const decode = (s: string) => decodeURIComponent(s.replace(/\+/g, ' '));
class Query {
  private entries: [string, string][];
  constructor(query: string) {
    this.entries = query
      .split('&')
      .filter(Boolean)
      .map((pair) => {
        const [key, ...value] = pair.split('=');
        return [decode(key), decode(value.join('='))];
      });
  }
  forEach(work: (value: string, key: string) => void) {
    for (const [k, v] of this.entries) work(v, k);
  }
  getAll(key: string) {
    return this.entries.filter(([k]) => k === key).map(([, v]) => v);
  }
  get(key: string) {
    return this.getAll(key)[0] ?? null;
  }
  has(key: string) {
    return this.get(key) !== null;
  }
}
Object.assign(globalThis, {
  resolveRequest(id: number, error: string, value: string) {
    const finish = pending.get(id);
    pending.delete(id);
    finish?.(error, value);
  },
  URL: class {
    origin: string;
    constructor(url: string) {
      this.origin = call('origin', url);
    }
  },
  URLSearchParams: Query,
  Headers,
  async fetch(
    url: string,
    options: { method?: string; headers?: Headers | Record<string, string>; body?: string } = {},
  ) {
    const headers = options.headers instanceof Headers ? options.headers.values : options.headers;
    const reply = JSON.parse(
      await request('fetch', { url, method: options.method ?? 'GET', headers, body: options.body }),
    );
    return {
      status: reply.status,
      ok: reply.status >= 200 && reply.status < 300,
      headers: new Headers(reply.headers),
      text: async () => reply.text,
      json: async () => JSON.parse(reply.text),
    };
  },
  authCallback: () => call('callback', null),
  openAuthSession: (url: string) => request('authorize', url),
  crypto: {
    getRandomValues: (out: Uint8Array) => {
      out.set(call<Uint8Array>('random', out.length));
      return out;
    },
    subtle: {
      digest: async (name: string, data: Uint8Array) => {
        if (name !== 'SHA-256') throw Error('Unsupported digest');
        return call<Uint8Array>('sha256', data).buffer;
      },
    },
  },
  btoa: (text: string) => call('btoa', text),
  atob: (text: string) => call('atob', text),
  TextEncoder: class {
    encode(s: string) {
      return call('encode', s);
    }
  },
  TextDecoder: class {
    decode(data: Uint8Array) {
      return call('decode', data);
    }
  },
});
