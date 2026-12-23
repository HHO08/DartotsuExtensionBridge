import { clearTimers, fireTimer } from './globals.js';
import './fetch.js';
import * as native from './native.js';

let runtime;
let running = 0;

const failure = (e) =>
  e instanceof Error ? e.message || e.name : String(e?.message ?? e);

globalThis.__host = {
  fireTimer,
  httpReply: native.httpReply,
  /// Loads [code] for `kind` ("nuvio" or "seanime"). Throws when it doesn't
  /// compile.
  init(kind, code, options) {
    const { init, methods } = kind === 'nuvio' ? kinds.nuvio() : kinds.seanime();
    init(code, options ?? {});
    runtime = methods;
  },
  /// Runs a method and reports its JSON result to Dart under [id].
  call(id, name, args) {
    running++;
    const done = (ok, value) => {
      if (--running === 0) clearTimers();
      native.settle(id, ok, value);
    };
    Promise.resolve()
      .then(() => runtime[name](...args))
      .then(
        (value) => done(true, value === undefined ? null : value),
        (e) => {
          console.error(e);
          done(false, failure(e));
        },
      );
  },
};

// Both are bundled, but only the one in use runs its setup.
const kinds = {
  nuvio: () => require('./nuvio.js'),
  seanime: () => require('./seanime.js'),
};
