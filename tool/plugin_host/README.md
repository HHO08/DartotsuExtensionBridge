# Plugin host

The JavaScript environment Nuvio and Seanime plugins expect (`fetch`, `URL`,
timers, `cheerio`, `crypto-js`, `LoadDoc`, …), bundled into
`assets/js/plugin_host.js` and loaded by
`lib/Engines/JavaScriptEngine/PluginWorker.dart` before any plugin code.

```sh
cd tool/plugin_host
npm install
npm run build   # rewrites assets/js/plugin_host.js
npm test        # runs the bundle in QuickJS
```

Commit the rebuilt asset together with the source change. The bundled packages
(cheerio, crypto-js, sucrase, core-js, buffer) are all MIT licensed.
