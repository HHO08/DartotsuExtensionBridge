// Runs the built host in QuickJS the way PluginWorker does, with Node behind
// the native calls.
import { randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { getQuickJS } from 'quickjs-emscripten';

const bundle = readFileSync(
  new URL('../../assets/js/plugin_host.js', import.meta.url),
  'utf8',
);

async function nodeFetch(req) {
  try {
    const res = await fetch(req.url, {
      method: req.method,
      headers: req.headers,
      body: req.base64 ? Buffer.from(req.base64, 'base64') : req.text,
      redirect: req.follow ? 'follow' : 'manual',
      signal: AbortSignal.timeout(req.timeout || 20000),
    });
    const bytes = Buffer.from(await res.arrayBuffer());
    const text = bytes.toString('utf8');
    const lossless = Buffer.from(text, 'utf8').equals(bytes);
    return {
      status: res.status,
      reason: res.statusText,
      url: res.url,
      redirected: res.redirected,
      headers: Object.fromEntries(res.headers),
      text: lossless ? text : bytes.toString('latin1'),
      ...(lossless ? {} : { base64: bytes.toString('base64') }),
    };
  } catch (e) {
    return { error: `${e?.cause?.code ?? e}` };
  }
}

export async function createHost(kind, code, options = {}, { http = nodeFetch, log = () => {} } = {}) {
  const QuickJS = await getQuickJS();
  const vm = QuickJS.newContext();
  vm.runtime.setMaxStackSize(1024 * 1024 * 4);
  const pending = new Map();
  let next = 1;

  const check = (result) => {
    if (result.error) {
      const e = vm.dump(result.error);
      result.error.dispose();
      throw new Error(e?.message ? `${e.name}: ${e.message}\n${e.stack}` : String(e));
    }
    result.value.dispose();
  };
  const pump = () => vm.runtime.executePendingJobs();

  const handlers = {
    hostLog: ([level, text]) => log(level, text),
    hostRandom: ([n]) => JSON.stringify([...randomBytes(n)]),
    hostSleep: () => {},
    hostTimer: ([id, ms]) => {
      setTimeout(() => {
        if (!vm.alive) return;
        check(vm.evalCode(`__host.fireTimer(${id})`));
        pump();
      }, ms);
    },
    hostHttp: ([id, req]) => {
      http(req).then((reply) => {
        if (!vm.alive) return;
        check(vm.evalCode(`__host.httpReply(${id}, ${JSON.stringify(reply)})`));
        pump();
      });
    },
    hostResult: ([id, ok, value]) => {
      const waiting = pending.get(id);
      pending.delete(id);
      if (ok) waiting.resolve(value);
      else waiting.reject(new Error(value));
    },
  };
  const send = vm.newFunction('sendMessage', (channel, message) => {
    const out = handlers[vm.getString(channel)](JSON.parse(vm.getString(message)));
    return out === undefined ? vm.undefined : vm.newString(String(out));
  });
  vm.setProp(vm.global, 'sendMessage', send);
  send.dispose();

  // What flutter_qjs declares in every runtime.
  check(vm.evalCode('var console = { log() {} }; function setTimeout() {}'));
  check(vm.evalCode(bundle, 'plugin_host.js'));
  check(vm.evalCode(`__host.init(${JSON.stringify(kind)}, ${JSON.stringify(code)}, ${JSON.stringify(options)})`));

  return {
    call(name, ...args) {
      const id = next++;
      return new Promise((resolve, reject) => {
        pending.set(id, { resolve, reject });
        check(vm.evalCode(`__host.call(${id}, ${JSON.stringify(name)}, ${JSON.stringify(args)})`));
        pump();
      });
    },
    eval(expression) {
      const result = vm.evalCode(expression);
      if (result.error) {
        const e = vm.dump(result.error);
        result.error.dispose();
        throw new Error(e?.message ?? String(e));
      }
      const value = vm.dump(result.value);
      result.value.dispose();
      return value;
    },
  };
}
