// Everything that goes through to Dart. `sendMessage` returns the handler's
// value; slower answers come back through `__host`.
const send = (channel, payload) =>
  globalThis.sendMessage(channel, JSON.stringify(payload));

const waiting = new Map();
let lastRequest = 0;

export const log = (level, text) => send('hostLog', [level, text]);
/// Resolves with Dart's reply (see `PluginWorker`).
export const http = (request) =>
  new Promise((resolve) => {
    waiting.set(++lastRequest, resolve);
    send('hostHttp', [lastRequest, request]);
  });
export const httpReply = (id, reply) => {
  waiting.get(id)?.(reply);
  waiting.delete(id);
};
export const timer = (id, ms) => send('hostTimer', [id, ms]);
export const sleep = (ms) => send('hostSleep', [ms]);
export const randomBytes = (n) => JSON.parse(send('hostRandom', [n]));
export const settle = (id, ok, value) => send('hostResult', [id, ok, value]);
