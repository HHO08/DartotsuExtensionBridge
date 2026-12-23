import assert from 'node:assert/strict';
import test from 'node:test';
import { createHost } from './harness.mjs';

const nuvio = (code, options) =>
  createHost('nuvio', `module.exports = { getStreams: async (id, type, s, e) => { ${code} } };`, { id: 'demo' }, options);
const run = async (host, extra = {}) =>
  host.call('getStreams', { tmdbId: '1', mediaType: 'tv', season: 2, episode: 3 }, {}, '', extra);

test('getStreams receives its arguments', async () => {
  const host = await nuvio('return [{ url: `${id}/${type}/${s}/${e}/${SCRAPER_ID}` }];');
  assert.deepEqual(await run(host), [{ url: '1/tv/2/3/demo' }]);
});

test('a plain function declaration is enough', async () => {
  const host = await createHost('nuvio', 'function getStreams() { return Promise.resolve([{ url: "x" }]); }');
  assert.equal((await run(host)).length, 1);
});

test('settings and the TMDB key reach the plugin', async () => {
  const host = await nuvio('return [{ url: SCRAPER_SETTINGS.server + globalThis.TMDB_API_KEY }];');
  const out = await host.call('getStreams', {}, { server: 'a' }, 'key');
  assert.equal(out[0].url, 'akey');
});

test('errors are reported', async () => {
  const host = await nuvio('throw new Error("nope");');
  await assert.rejects(run(host), /nope/);
});

test('cheerio traverses and filters', async () => {
  const host = await nuvio(`
    const $ = require('cheerio-without-node-native').load('<ul id="l"><li class="a">1</li><li>2</li></ul><p>x</p>');
    return [{ url: [
      $('li').first().parent().attr('id'),
      $('#l').children('.a').text(),
      $('li').filter('.a').length,
      $('li').map((i, el) => $(el).text()).get().join('-'),
      $('li').eq(1).prev().text(),
    ].join('|') }];`);
  assert.equal((await run(host))[0].url, 'l|1|1|1-2|1');
});

test('crypto-js round-trips passphrases and hashes', async () => {
  const host = await nuvio(`
    const C = require('crypto-js');
    const sealed = C.AES.encrypt('secret', 'pass').toString();
    return [{ url: C.AES.decrypt(sealed, 'pass').toString(C.enc.Utf8) + ':' + C.SHA512('a').toString().length
      + ':' + C.AES.decrypt('U2FsdGVkX19GRHc1jgKyhTIuQS3pfXHeVOcvbdeyXUw=', 'pass').sigBytes }];`);
  assert.match((await run(host))[0].url, /^secret:128:/);
});

test('fetch exposes text, bytes, cookies and redirects', async () => {
  const seen = [];
  const host = await nuvio(
    `
    const res = await fetch('https://e.x/a', { method: 'post', headers: { 'X-A': 1 }, body: new URLSearchParams({ q: 'a b' }) });
    const bin = await fetch('https://e.x/b');
    return [{ url: [res.ok, (await res.json()).v, res.headers.get('Content-Type'), res.headers.getSetCookie().length,
      new Uint8Array(await bin.arrayBuffer()).join(',')].join('|') }];`,
    {
      http: async (req) => {
        seen.push(req);
        return req.url.endsWith('/b')
          ? { status: 200, url: req.url, headers: {}, text: 'ÿ', base64: '/wA=' }
          : {
              status: 201,
              url: req.url,
              headers: {
                'content-type': 'application/json',
                'set-cookie': 'a=1; expires=Wed, 09 Jun 2027 10:18:14 GMT, b=2; path=/',
              },
              text: '{"v":5}',
            };
      },
    },
  );
  assert.equal((await run(host))[0].url, 'true|5|application/json|2|255,0');
  assert.equal(seen[0].method, 'POST');
  assert.equal(seen[0].text, 'q=a+b');
  assert.equal(seen[0].headers['x-a'], '1');
  assert.match(seen[0].headers['content-type'], /urlencoded/);
});

test('timers, intervals and aborts work', async () => {
  const host = await nuvio(
    `
    let n = 0;
    await new Promise((done) => { const t = setInterval(() => { if (++n === 3) { clearInterval(t); done(); } }, 1); });
    const c = new AbortController();
    setTimeout(() => c.abort(), 5);
    try { await fetch('https://e.x', { signal: c.signal }); } catch (e) { return [{ url: n + e.name }]; }
    return [];`,
    { http: () => new Promise(() => {}) },
  );
  assert.equal((await run(host))[0].url, '3AbortError');
});

test('onSettings describes the settings', async () => {
  const host = await createHost('nuvio', 'module.exports = { getStreams() {}, onSettings: () => [{ key: "k", type: "toggle" }] };');
  assert.deepEqual(await host.call('settings', {}), [{ key: 'k', type: 'toggle' }]);
});

const seanime = (body, options) =>
  createHost(
    'seanime',
    `/// <reference path="./x.d.ts" />
    enum Kind { A = 'a' }
    type Hit = { id: string }
    class Provider {
      private base: string = 'https://e.x';
      getSettings(): Settings { return { episodeServers: ['One'], supportsDub: true } }
      async search(opts: SearchOptions): Promise<Hit[]> { ${body} }
    }`,
    { typescript: true },
    options,
  );

test('TypeScript extensions run', async () => {
  const host = await seanime('return [{ id: `${opts.query!}${Kind.A}${this.base as string}` }];');
  assert.deepEqual(await host.call('search', [{ query: 'q' }], {}), [{ id: 'qahttps://e.x' }]);
  assert.deepEqual((await host.call('getSettings', [], {})).episodeServers, ['One']);
  assert.equal(await host.call('findEpisodes', ['x'], {}), null);
});

test('TypeScript labelled as JavaScript runs', async () => {
  const host = await createHost('seanime', 'class Provider { private x: number = 4; async search(): Promise<any> { return [this.x]; } }');
  assert.deepEqual(await host.call('search', [], {}), [4]);
});

test('LoadDoc follows goquery', async () => {
  const host = await seanime(`
    const $ = LoadDoc('<div><a href="/1" data-id="7">one</a><a href="/2">two</a></div>');
    const out: string[] = [];
    $('a').each((i, el) => { out.push(i + el.attr('href')!); });
    return [{ id: [out.join(), $('a').length(), $('a').first().data('id'), $('div').find('a').map((i, e) => e.text()).join('+'),
      $('a').filter((i, e) => e.text() === 'two').attr('href'), new Doc('<b>x</b>').find('b').text()].join('|') }];`);
  assert.equal((await host.call('search', [{}], {}))[0].id, '0/1,1/2|2|7|one+two|/2|x');
});

test('Seanime fetch reads synchronously', async () => {
  const host = await seanime(
    `const r = await fetch('https://e.x', { method: 'POST', body: { a: 1 } });
     return [{ id: [r.text().length, r.json().v, r.headers['Content-Type'], r.headers.get('content-type'), r.cookies.s, $getUserPreference('p')].join('|') }];`,
    {
      http: async (req) => {
        assert.equal(req.text, '{"a":1}');
        return { status: 200, url: req.url, headers: { 'content-type': 'j', 'set-cookie': 's=9; path=/' }, text: '{"v":1}' };
      },
    },
  );
  assert.equal((await host.call('search', [{}], { p: 'z' }))[0].id, '7|1|j|j|9|z');
});

test('CryptoJS accepts byte arrays and title helpers rank', async () => {
  const host = await seanime(`
    const key = $toBytes('0123456789abcdef');
    const sealed = CryptoJS.AES.encrypt('hi', key, { iv: key }).toString();
    return [{ id: [CryptoJS.AES.decrypt(sealed, key, { iv: key }).toString(CryptoJS.enc.Utf8),
      $scannerUtils.extractSeasonNumber('Overlord 2nd Season'),
      $scannerUtils.findBestMatch('Overlord II', ['Overlord', 'Overlord Season 2'])].join('|') }];`);
  assert.equal((await host.call('search', [{}], {}))[0].id, 'hi|2|Overlord Season 2');
});
