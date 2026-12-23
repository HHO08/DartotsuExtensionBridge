import URLImpl from 'core-js-pure/actual/url';
import URLSearchParamsImpl from 'core-js-pure/actual/url-search-params';
import structuredCloneImpl from 'core-js-pure/actual/structured-clone';
import atobImpl from 'core-js-pure/actual/atob';
import btoaImpl from 'core-js-pure/actual/btoa';
import { Buffer } from 'buffer';
import CryptoJS from 'crypto-js';
import * as native from './native.js';

const g = globalThis;

export function define(name, value) {
  const own = Object.getOwnPropertyDescriptor(g, name);
  if (own && !own.configurable) {
    // flutter_qjs declares `console` and `setTimeout` with `var` and `function`.
    g[name] = value;
    return;
  }
  Object.defineProperty(g, name, {
    value,
    writable: true,
    configurable: true,
    enumerable: false,
  });
}

function polyfill(name, value) {
  if (typeof g[name] === 'undefined') define(name, value);
}

for (const alias of ['global', 'window', 'self']) define(alias, g);

// console

function printable(value) {
  if (typeof value === 'string') return value;
  if (value instanceof Error) {
    return value.stack ? `${value.message}\n${value.stack}` : `${value}`;
  }
  try {
    const json = JSON.stringify(value);
    return json === undefined ? String(value) : json;
  } catch (_) {
    return String(value);
  }
}

const print =
  (level) =>
  (...args) => {
    native.log(level, args.map(printable).join(' '));
  };
define('console', {
  log: print('log'),
  info: print('log'),
  debug: print('log'),
  trace: print('log'),
  warn: print('warn'),
  error: print('error'),
  time() {},
  timeEnd() {},
  group() {},
  groupEnd() {},
});

// timers

const timers = new Map();
let lastTimer = 0;

function schedule(callback, delay, args, repeat) {
  if (typeof callback !== 'function') {
    throw new TypeError('Timer callback must be a function');
  }
  const ms = Math.max(repeat ? 1 : 0, Math.floor(Number(delay)) || 0);
  const id = ++lastTimer;
  timers.set(id, { callback, args, ms, repeat });
  native.timer(id, ms);
  return id;
}

export function fireTimer(id) {
  const entry = timers.get(id);
  if (!entry) return;
  if (!entry.repeat) timers.delete(id);
  try {
    entry.callback.apply(g, entry.args);
  } catch (e) {
    g.console.error(e);
  }
  if (entry.repeat && timers.has(id)) native.timer(id, entry.ms);
}

/// Drops the timers of a finished plugin call.
export const clearTimers = () => timers.clear();

const clear = (id) => {
  timers.delete(Number(id));
};
define('setTimeout', (cb, ms, ...args) => schedule(cb, ms, args, false));
define('setInterval', (cb, ms, ...args) => schedule(cb, ms, args, true));
define('setImmediate', (cb, ...args) => schedule(cb, 0, args, false));
define('clearTimeout', clear);
define('clearInterval', clear);
define('clearImmediate', clear);
polyfill('queueMicrotask', (cb) => {
  Promise.resolve().then(cb);
});

// text and binary

define('URL', URLImpl);
define('URLSearchParams', URLSearchParamsImpl);
define('Buffer', Buffer);
polyfill('atob', atobImpl);
polyfill('btoa', btoaImpl);
polyfill('structuredClone', structuredCloneImpl);

export function toBytes(data) {
  if (data == null) return new Uint8Array(0);
  if (typeof data === 'string') return new Uint8Array(Buffer.from(data, 'utf8'));
  if (data instanceof Uint8Array) return data;
  if (data instanceof ArrayBuffer) return new Uint8Array(data);
  if (ArrayBuffer.isView(data)) {
    return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
  }
  if (Array.isArray(data)) return new Uint8Array(data);
  if (Array.isArray(data.words) && typeof data.sigBytes === 'number') {
    const out = new Uint8Array(data.sigBytes);
    for (let i = 0; i < out.length; i++) {
      out[i] = (data.words[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff;
    }
    return out;
  }
  return toBytes(JSON.stringify(data));
}

polyfill(
  'TextEncoder',
  class TextEncoder {
    get encoding() {
      return 'utf-8';
    }
    encode(text = '') {
      return toBytes(String(text));
    }
  },
);

polyfill(
  'TextDecoder',
  class TextDecoder {
    constructor(label = 'utf-8') {
      this.encoding = String(label).toLowerCase();
    }
    decode(data) {
      const bytes = Buffer.from(toBytes(data));
      const name = /^utf-?16/.test(this.encoding)
        ? 'utf16le'
        : /^(iso-8859|latin|windows-125|ascii)/.test(this.encoding)
          ? 'latin1'
          : 'utf8';
      const text = bytes.toString(name);
      return text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
    }
  },
);

// abort

class AbortError extends Error {
  constructor(message = 'The operation was aborted', name = 'AbortError') {
    super(message);
    this.name = name;
  }
}
polyfill('DOMException', AbortError);

class AbortSignal {
  constructor() {
    this.aborted = false;
    this.reason = undefined;
    this.onabort = null;
    this._listeners = [];
  }
  addEventListener(type, listener) {
    if (type === 'abort') this._listeners.push(listener);
  }
  removeEventListener(type, listener) {
    this._listeners = this._listeners.filter((l) => l !== listener);
  }
  throwIfAborted() {
    if (this.aborted) throw this.reason;
  }
  _abort(reason) {
    if (this.aborted) return;
    this.aborted = true;
    this.reason = reason === undefined ? new AbortError() : reason;
    const event = { type: 'abort', target: this };
    for (const listener of [this.onabort, ...this._listeners]) {
      try {
        if (typeof listener === 'function') listener.call(this, event);
        else if (listener) listener.handleEvent(event);
      } catch (e) {
        g.console.error(e);
      }
    }
  }
  static abort(reason) {
    const signal = new AbortSignal();
    signal._abort(reason);
    return signal;
  }
  static timeout(ms) {
    const signal = new AbortSignal();
    g.setTimeout(
      () => signal._abort(new AbortError('Timed out', 'TimeoutError')),
      ms,
    );
    return signal;
  }
  static any(signals) {
    const joined = new AbortSignal();
    for (const signal of signals) {
      if (signal.aborted) joined._abort(signal.reason);
      else signal.addEventListener('abort', () => joined._abort(signal.reason));
    }
    return joined;
  }
}
define('AbortSignal', AbortSignal);
define(
  'AbortController',
  class AbortController {
    constructor() {
      this.signal = new AbortSignal();
    }
    abort(reason) {
      this.signal._abort(reason);
    }
  },
);

// crypto

// crypto-js looks for a random source when it loads and keeps a throwing one
// when there is none, so its generator is replaced.
CryptoJS.lib.WordArray.random = (n) =>
  CryptoJS.lib.WordArray.create(new Uint8Array(native.randomBytes(n)));

export const wordsOf = (data) =>
  CryptoJS.lib.WordArray.create(new Uint8Array(toBytes(data)));

const hashers = {
  'SHA-1': CryptoJS.SHA1,
  'SHA-256': CryptoJS.SHA256,
  'SHA-384': CryptoJS.SHA384,
  'SHA-512': CryptoJS.SHA512,
};

define('crypto', {
  getRandomValues(array) {
    const bytes = new Uint8Array(array.buffer, array.byteOffset, array.byteLength);
    bytes.set(native.randomBytes(bytes.length));
    return array;
  },
  randomUUID() {
    const b = native.randomBytes(16);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const hex = b.map((v) => v.toString(16).padStart(2, '0')).join('');
    return hex.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, '$1-$2-$3-$4-$5');
  },
  subtle: {
    async digest(algorithm, data) {
      const name = String(algorithm?.name ?? algorithm).toUpperCase();
      const hash = hashers[name];
      if (!hash) throw new Error(`Unsupported digest ${name}`);
      return toBytes(hash(wordsOf(data))).buffer;
    },
  },
});
define('CryptoJS', CryptoJS);

// environment

const started = Date.now();
polyfill('performance', { now: () => Date.now() - started, timeOrigin: started });
polyfill('navigator', { userAgent: 'Mozilla/5.0', language: 'en-US' });
polyfill('process', { env: {}, platform: 'android', nextTick: g.queueMicrotask });

export { CryptoJS, Buffer };
