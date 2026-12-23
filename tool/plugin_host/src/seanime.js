import * as cheerio from 'cheerio/slim';
import { transform } from 'sucrase';
import { CryptoJS, define, toBytes, wordsOf } from './globals.js';
import { request, replyBytes, replyJson, splitCookies } from './fetch.js';
import * as native from './native.js';
import { scannerUtils, parseRelease } from './scanner.js';

// Documents: Seanime hands plugins goquery selections, whose callbacks take
// (index, selection) and whose length is a method.

class DocSelection {
  constructor($, nodes, previous) {
    this._$ = $;
    this._nodes = nodes;
    this._previous = previous;
  }
  _wrap(nodes) {
    return new DocSelection(this._$, nodes, this);
  }
  _one(node) {
    return new DocSelection(this._$, this._$(node), this);
  }
  _predicate(match) {
    return typeof match === 'function'
      ? (i, node) => Boolean(match(i, this._one(node)))
      : match;
  }
  length() {
    return this._nodes.length;
  }
  text() {
    return this._nodes.text();
  }
  html() {
    return this._nodes.html();
  }
  attr(name) {
    return this._nodes.attr(name);
  }
  attrs() {
    return { ...(this._nodes.attr() ?? {}) };
  }
  data(name) {
    const attrs = this._nodes.attr() ?? {};
    if (name) return attrs[`data-${name}`];
    return Object.fromEntries(
      Object.entries(attrs)
        .filter(([k]) => k.startsWith('data-'))
        .map(([k, v]) => [k.slice(5), v]),
    );
  }
  each(callback) {
    this._nodes.each((i, node) => {
      callback(i, this._one(node));
    });
    return this;
  }
  map(callback) {
    return this._nodes.toArray().map((node, i) => callback(i, this._one(node)));
  }
  end() {
    return this._previous ?? this;
  }
  eq(index) {
    return this._wrap(this._nodes.eq(index));
  }
  first() {
    return this._wrap(this._nodes.first());
  }
  last() {
    return this._wrap(this._nodes.last());
  }
  contents() {
    return this._wrap(this._nodes.contents());
  }
  contentsFiltered(selector) {
    return this._wrap(this._nodes.contents().filter(selector));
  }
  filter(match) {
    return this._wrap(this._nodes.filter(this._predicate(match)));
  }
  not(match) {
    return this._wrap(this._nodes.not(this._predicate(match)));
  }
  is(match) {
    return this._nodes.is(this._predicate(match));
  }
  [Symbol.iterator]() {
    return this._nodes.toArray().map((node) => this._one(node))[Symbol.iterator]();
  }
}
for (const name of [
  'find', 'children', 'closest', 'has', 'next', 'nextAll', 'nextUntil',
  'parent', 'parents', 'parentsUntil', 'prev', 'prevAll', 'prevUntil',
  'siblings',
]) {
  DocSelection.prototype[name] = function (...args) {
    return this._wrap(this._nodes[name](...args.filter((a) => a !== undefined)));
  };
}

define('Doc', function Doc(html) {
  const $ = cheerio.load(String(html ?? ''));
  return new DocSelection($, $.root());
});
define('LoadDoc', (html) => {
  const $ = cheerio.load(String(html ?? ''));
  return (selector) =>
    selector instanceof DocSelection
      ? selector
      : new DocSelection($, selector ? $(selector) : $.root());
});

// fetch: bodies are read synchronously and headers are a plain object.

const canonical = (name) =>
  name.replace(/(^|-)([a-z])/g, (_, dash, c) => dash + c.toUpperCase());

function headerMap(headers) {
  const out = {};
  for (const [name, value] of Object.entries(headers ?? {})) {
    out[canonical(name)] = value;
  }
  const lookup = Object.create({
    get: (name) => headers?.[String(name).toLowerCase()] ?? null,
    has: (name) => String(name).toLowerCase() in (headers ?? {}),
    getSetCookie: () => splitCookies(headers?.['set-cookie']),
  });
  const byLowerCase = new Proxy(Object.assign(lookup, out), {
    get(target, key) {
      if (key in target || typeof key !== 'string') return target[key];
      return headers?.[key.toLowerCase()];
    },
  });
  return byLowerCase;
}

define('fetch', async (url, options) => {
  const reply = await request(url, options ?? {});
  const cookies = {};
  const setCookies = splitCookies(reply.headers?.['set-cookie']);
  for (const cookie of setCookies) {
    const [pair] = cookie.split(';');
    const at = pair.indexOf('=');
    if (at > 0) cookies[pair.slice(0, at).trim()] = pair.slice(at + 1).trim();
  }
  const rawHeaders = {};
  for (const [name, value] of Object.entries(reply.headers ?? {})) {
    rawHeaders[canonical(name)] = name === 'set-cookie' ? setCookies : [value];
  }
  return {
    status: reply.status,
    statusText: `${reply.status} ${reply.reason ?? ''}`.trim(),
    method: String(options?.method || 'GET').toUpperCase(),
    ok: reply.status >= 200 && reply.status < 300,
    url: reply.url,
    redirected: reply.redirected ?? false,
    headers: headerMap(reply.headers),
    rawHeaders,
    cookies,
    contentType: reply.headers?.['content-type'] ?? '',
    contentLength: Number(reply.headers?.['content-length'] ?? -1),
    body: reply.text ?? '',
    text: () => reply.text ?? '',
    json: () => replyJson(reply),
    arrayBuffer: () => new Uint8Array(replyBytes(reply)).buffer,
  };
});

// CryptoJS here takes byte arrays as keys and vectors as well.

const words = (value) =>
  value instanceof Uint8Array || value instanceof ArrayBuffer || Array.isArray(value)
    ? wordsOf(value)
    : value;
const cipherConfig = (cfg) => (cfg?.iv ? { ...cfg, iv: words(cfg.iv) } : cfg);
const AES = {
  encrypt: (message, key, cfg) =>
    CryptoJS.AES.encrypt(words(message), words(key), cipherConfig(cfg)),
  decrypt: (message, key, cfg) => {
    const raw = words(message);
    const cipher =
      typeof raw === 'string' || raw?.ciphertext
        ? raw
        : CryptoJS.lib.CipherParams.create({ ciphertext: raw });
    return CryptoJS.AES.decrypt(cipher, words(key), cipherConfig(cfg));
  },
};
const enc = {};
for (const [name, codec] of Object.entries(CryptoJS.enc)) {
  enc[name] = {
    stringify: (value) => codec.stringify(words(value)),
    parse: (text) => codec.parse(text),
  };
}
define('CryptoJS', { ...CryptoJS, AES, enc });

// $ helpers

const memory = new Map();
define('$store', {
  get: (key) => memory.get(key),
  set: (key, value) => {
    memory.set(key, value);
  },
  has: (key) => memory.has(key),
  remove: (key) => {
    memory.delete(key);
  },
  removeAll: () => memory.clear(),
  clear: () => memory.clear(),
  length: () => memory.size,
  getAll: () => Object.fromEntries(memory),
  getOrSet: (key, create) => {
    if (!memory.has(key)) memory.set(key, create());
    return memory.get(key);
  },
});
define('$isOffline', () => false);
define('__isOffline__', false);
define('$toString', (value) => {
  if (value == null) return '';
  if (value instanceof Uint8Array || value instanceof ArrayBuffer) {
    return new TextDecoder().decode(value);
  }
  return typeof value === 'object' ? JSON.stringify(value) : String(value);
});
define('$toBytes', toBytes);
define('$sleep', (ms) => {
  native.sleep(Number(ms) || 0);
});
define('$clone', (value) => structuredClone(value));
define('$scannerUtils', scannerUtils);
define('$habari', { parse: parseRelease });
define('ChromeDP', {
  newBrowser() {
    throw new Error('This extension needs a Chrome browser, which is only available in Seanime');
  },
  scrape() {
    return this.newBrowser();
  },
  evaluate() {
    return this.newBrowser();
  },
});

let preferences = {};
define('$getUserPreference', (key) => preferences[key]);

const compile = (source) =>
  new Function(
    'module',
    'exports',
    'require',
    `${source}
;return typeof Provider === 'function' ? Provider
  : module.exports.Provider ?? module.exports.default ?? globalThis.Provider;`,
  );

const stripTypes = (code, isModule) =>
  transform(code, {
    transforms: isModule ? ['typescript', 'imports'] : ['typescript'],
    disableESTransforms: true,
  }).code;

/// Compiles the extension. Some manifests call TypeScript JavaScript, so code
/// that doesn't parse gets its types stripped as well.
export function init(code, options) {
  const isModule = /^\s*(import|export)\s/m.test(code);
  let Provider;
  if (!options.typescript && !isModule) {
    try {
      Provider = compile(code);
    } catch (_) {}
  }
  Provider ??= compile(stripTypes(code, isModule));
  const module = { exports: {} };
  const found = Provider.call(globalThis, module, module.exports, () => ({}));
  if (typeof found !== 'function') throw new Error('Provider class not found');
  define('Provider', found);
}

const call =
  (name) =>
  async (args, prefs) => {
    preferences = prefs ?? {};
    const provider = new globalThis.Provider();
    if (typeof provider[name] !== 'function') return null;
    return (await provider[name](...args)) ?? null;
  };

export const methods = {
  search: call('search'),
  findEpisodes: call('findEpisodes'),
  findEpisodeServer: call('findEpisodeServer'),
  findChapters: call('findChapters'),
  findChapterPages: call('findChapterPages'),
  getSettings: call('getSettings'),
  smartSearch: call('smartSearch'),
  getTorrentMagnetLink: call('getTorrentMagnetLink'),
};
