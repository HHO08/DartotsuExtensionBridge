import * as cheerio from 'cheerio/slim';
import { Buffer, CryptoJS } from './globals.js';

const cheerioModule = { ...cheerio, default: cheerio };

const modules = {
  cheerio: cheerioModule,
  'cheerio-without-node-native': cheerioModule,
  'react-native-cheerio': cheerioModule,
  'crypto-js': CryptoJS,
  buffer: { Buffer },
};

export function requireModule(name) {
  const key = String(name).replace(/^node:/, '');
  if (modules[key]) return modules[key];
  const part = /^crypto-js\/(.+?)(\.js)?$/.exec(key)?.[1];
  if (part) {
    const found = Object.keys(CryptoJS).find(
      (k) => k.toLowerCase() === part.replace(/^enc-/, '').replace(/-/g, '').toLowerCase(),
    );
    if (found) return CryptoJS[found];
    const encoding = Object.keys(CryptoJS.enc).find(
      (k) => `enc-${k.toLowerCase()}` === part,
    );
    return encoding ? CryptoJS.enc[encoding] : CryptoJS;
  }
  if (key === 'axios' || key === 'node-fetch') return globalThis.fetch;
  throw new Error(`Module "${name}" is not available to plugins`);
}

globalThis.cheerio = cheerioModule;
globalThis.require = requireModule;

let load;

/// Compiles the scraper. Every call starts from a fresh module, as in Nuvio.
export function init(code, options) {
  const factory = new Function(
    'module',
    'exports',
    'require',
    `${code}
;if (typeof getStreams === 'function' && !module.exports.getStreams) module.exports.getStreams = getStreams;
if (typeof onSettings === 'function' && !module.exports.onSettings) module.exports.onSettings = onSettings;`,
  );
  globalThis.SCRAPER_ID = options.id ?? '';
  load = () => {
    delete globalThis.getStreams;
    delete globalThis.onSettings;
    const module = { exports: {} };
    factory.call(globalThis, module, module.exports, requireModule);
    const own = module.exports?.default ?? module.exports;
    return {
      getStreams:
        module.exports?.getStreams ?? own?.getStreams ?? globalThis.getStreams,
      onSettings:
        module.exports?.onSettings ?? own?.onSettings ?? globalThis.onSettings,
    };
  };
}

export const methods = {
  async getStreams(request, settings, tmdbKey) {
    globalThis.SCRAPER_SETTINGS = settings ?? {};
    if (tmdbKey) globalThis.TMDB_API_KEY = tmdbKey;
    else delete globalThis.TMDB_API_KEY;
    const { getStreams } = load();
    if (typeof getStreams !== 'function') {
      throw new Error('The plugin has no getStreams function');
    }
    const result = await getStreams(
      request.tmdbId,
      request.mediaType,
      request.season ?? undefined,
      request.episode ?? undefined,
    );
    return Array.isArray(result) ? result : (result?.streams ?? []);
  },
  async settings(values) {
    globalThis.SCRAPER_SETTINGS = values ?? {};
    const { onSettings } = load();
    return typeof onSettings === 'function' ? await onSettings() : [];
  },
};
