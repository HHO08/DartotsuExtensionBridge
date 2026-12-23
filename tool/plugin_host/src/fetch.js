import { Buffer, define, toBytes } from './globals.js';
import * as native from './native.js';

class Headers {
  constructor(init) {
    this._map = new Map();
    if (!init) return;
    if (init instanceof Headers) init.forEach((v, k) => this.append(k, v));
    else if (typeof init[Symbol.iterator] === 'function') {
      for (const [k, v] of init) this.append(k, v);
    } else {
      for (const k of Object.keys(init)) {
        if (init[k] !== undefined) this.append(k, init[k]);
      }
    }
  }
  get(name) {
    return this._map.get(String(name).toLowerCase()) ?? null;
  }
  has(name) {
    return this._map.has(String(name).toLowerCase());
  }
  set(name, value) {
    this._map.set(String(name).toLowerCase(), String(value));
  }
  append(name, value) {
    const known = this.get(name);
    this.set(name, known === null ? value : `${known}, ${value}`);
  }
  delete(name) {
    this._map.delete(String(name).toLowerCase());
  }
  getSetCookie() {
    return splitCookies(this.get('set-cookie'));
  }
  raw() {
    const out = {};
    for (const [k, v] of this._map) {
      out[k] = k === 'set-cookie' ? splitCookies(v) : [v];
    }
    return out;
  }
  forEach(callback, self) {
    for (const [k, v] of this._map) callback.call(self, v, k, this);
  }
  keys() {
    return this._map.keys();
  }
  values() {
    return this._map.values();
  }
  entries() {
    return this._map.entries();
  }
  [Symbol.iterator]() {
    return this._map.entries();
  }
  toJSON() {
    return Object.fromEntries(this._map);
  }
}

// Several Set-Cookie headers arrive joined with commas, which their dates
// contain too.
const splitCookies = (value) =>
  value ? value.split(/,\s*(?=[^;,=\s]+=)/) : [];

class FormData {
  constructor() {
    this._fields = [];
  }
  append(name, value, filename) {
    this._fields.push([String(name), value, filename]);
  }
  set(name, value, filename) {
    this.delete(name);
    this.append(name, value, filename);
  }
  delete(name) {
    this._fields = this._fields.filter((f) => f[0] !== name);
  }
  get(name) {
    return this._fields.find((f) => f[0] === name)?.[1] ?? null;
  }
  getAll(name) {
    return this._fields.filter((f) => f[0] === name).map((f) => f[1]);
  }
  has(name) {
    return this._fields.some((f) => f[0] === name);
  }
  forEach(callback) {
    for (const [name, value] of this._fields) callback(value, name, this);
  }
  entries() {
    return this._fields.map((f) => [f[0], f[1]])[Symbol.iterator]();
  }
  [Symbol.iterator]() {
    return this.entries();
  }
  _encode() {
    const boundary = `----bridge${native
      .randomBytes(12)
      .map((b) => b.toString(16).padStart(2, '0'))
      .join('')}`;
    const parts = [];
    for (const [name, value, filename] of this._fields) {
      const file = filename ? `; filename="${filename}"` : '';
      parts.push(
        Buffer.from(
          `--${boundary}\r\nContent-Disposition: form-data; name="${name}"${file}\r\n\r\n`,
        ),
        typeof value === 'object' && value !== null
          ? Buffer.from(toBytes(value))
          : Buffer.from(String(value)),
        Buffer.from('\r\n'),
      );
    }
    parts.push(Buffer.from(`--${boundary}--\r\n`));
    return {
      type: `multipart/form-data; boundary=${boundary}`,
      base64: Buffer.concat(parts).toString('base64'),
    };
  }
}

function encodeBody(body) {
  if (body === undefined || body === null) return {};
  if (typeof body === 'string') return { text: body };
  if (body instanceof FormData) return body._encode();
  if (body instanceof globalThis.URLSearchParams) {
    return {
      text: body.toString(),
      type: 'application/x-www-form-urlencoded;charset=UTF-8',
    };
  }
  if (body instanceof ArrayBuffer || ArrayBuffer.isView(body)) {
    return { base64: Buffer.from(toBytes(body)).toString('base64') };
  }
  if (typeof body === 'object') {
    return { text: JSON.stringify(body), type: 'application/json' };
  }
  return { text: String(body) };
}

/// The raw reply Dart sends back: status, reason, url, redirected, headers and
/// either `text`, or `base64` as well when the body isn't valid UTF-8.
export async function request(input, options = {}) {
  const url = typeof input === 'object' && input.url ? input.url : String(input);
  const init = typeof input === 'object' && input.url ? { ...input, ...options } : options;
  const signal = init.signal;
  signal?.throwIfAborted?.();

  const headers = new Headers(init.headers);
  const body = encodeBody(init.body);
  if (body.type && !headers.has('content-type')) {
    headers.set('content-type', body.type);
  }
  const call = native.http({
    url,
    method: String(init.method || 'GET').toUpperCase(),
    headers: headers.toJSON(),
    text: body.text,
    base64: body.base64,
    follow: init.redirect !== 'manual',
    timeout: Number(init.timeout) || 0,
  });
  const reply = signal
    ? await Promise.race([
        call,
        new Promise((_, reject) =>
          signal.addEventListener('abort', () => reject(signal.reason)),
        ),
      ])
    : await call;
  if (reply.error) throw new TypeError(`Network request failed: ${reply.error}`);
  return reply;
}

export function replyBytes(reply) {
  return reply.base64 != null
    ? new Uint8Array(Buffer.from(reply.base64, 'base64'))
    : toBytes(reply.text ?? '');
}

/// A malformed or empty body reads as null, which plugins rely on.
export function replyJson(reply) {
  try {
    return JSON.parse(reply.text);
  } catch (_) {
    return null;
  }
}

class Response {
  constructor(body, init = {}) {
    const reply = init._reply;
    this._reply = reply ?? { text: body == null ? '' : String(body) };
    this.status = reply?.status ?? init.status ?? 200;
    this.statusText = reply?.reason ?? init.statusText ?? '';
    this.url = reply?.url ?? '';
    this.redirected = reply?.redirected ?? false;
    this.headers = new Headers(reply?.headers ?? init.headers);
    this.type = 'basic';
    this.bodyUsed = false;
  }
  get ok() {
    return this.status >= 200 && this.status < 300;
  }
  async text() {
    return this._reply.text ?? '';
  }
  async json() {
    return replyJson(this._reply);
  }
  async bytes() {
    return replyBytes(this._reply);
  }
  async arrayBuffer() {
    return new Uint8Array(replyBytes(this._reply)).buffer;
  }
  clone() {
    return new Response(null, {
      _reply: { ...this._reply, status: this.status, headers: this.headers.toJSON() },
    });
  }
}

define('Headers', Headers);
define('FormData', FormData);
define('Response', Response);
define(
  'Request',
  class Request {
    constructor(input, init = {}) {
      Object.assign(this, { method: 'GET' }, init);
      this.url = typeof input === 'object' && input.url ? input.url : String(input);
      this.headers = new Headers(init.headers);
    }
  },
);
define('fetch', async (input, options) =>
  new Response(null, { _reply: await request(input, options ?? {}) }),
);

export { Headers, splitCookies };
