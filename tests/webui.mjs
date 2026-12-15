// Load actual AriaNg factories from an upstream checkout. Stub only the browser,
// Angular dependency injection and the transport. No network, npm or real secrets.
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { runInNewContext } from 'node:vm';

const source = process.argv[2];
assert(source, 'Usage: node tests/webui.mjs /path/to/AriaNg');
const bootstrap = readFileSync(new URL('../webui.js', import.meta.url), 'utf8');
const domain = 'dl.example.com';
const secret = randomBytes(32).toString('hex');
const endpoint = 'wss://' + domain + ':443/jsonrpc';

async function load(saved, config = { domain, secret }, ok = true) {
    const calls = { writes: 0, logs: [] };
    const noop = () => {};
    const services = {
        $window: { navigator: { language: 'en' } },
        $location: { host: () => domain, protocol: () => 'https', path: () => '/downloading' },
        $log: { info: noop, debug: (...args) => calls.logs.push(args) },
        $q: { defer: () => ({}) },
        $websocket: url => {
            calls.url = url;
            return { onMessage: noop, onOpen: noop, onClose: noop, send: data => calls.frame = JSON.parse(data) };
        },
        ariaNgLanguages: { en: {} },
        ariaNgStorageService: {
            isLocalStorageSupported: () => true, isCookiesSupported: () => false,
            get: () => structuredClone(saved),
            set: (_, value) => { saved = structuredClone(value); calls.writes++; }
        },
        ariaNgCommonService: {
            base64Decode: atob, base64Encode: btoa, generateUniqueId: () => 'unique'
        }
    };
    const decorators = {}, factories = {};
    const module = {
        constant(name, value) { services[name] = value; return this; },
        factory(name, spec) { factories[name] = spec; return this; },
        decorator(name, spec) { decorators[name] = spec; return this; }
    };
    const angular = {
        module: () => module, noop, copy: structuredClone, extend: Object.assign,
        isFunction: x => typeof x === 'function', isArray: Array.isArray,
        isUndefined: x => x === undefined, isDefined: x => x !== undefined,
        toJson: JSON.stringify, fromJson: JSON.parse,
        bootstrap() {
            for (const [name, spec] of Object.entries(factories)) {
                let instance = spec.at(-1)(...spec.slice(0, -1).map(d => services[d]));
                const decorate = decorators[name];
                if (decorate) instance = decorate.at(-1)(instance, ...decorate.slice(1, -1).map(d => services[d]));
                services[name] = instance;
            }
            services.ariaNgSettingService.setDebugMode(true);
            services.aria2RpcService.getVersion({});
            calls.started = true;
        }
    };
    for (const script of ['config/constants', 'config/aria2RpcConstants', 'services/ariaNgLogService',
        'services/ariaNgSettingService', 'services/aria2WebSocketRpcService', 'services/aria2RpcService']) {
        runInNewContext(readFileSync(join(source, 'src/scripts', script + '.js'), 'utf8'), { angular });
    }
    await runInNewContext(bootstrap, {
        angular, document: { body: {} }, location: new URL('https://' + domain + '/'),
        async fetch(url, opts) {
            calls.fetch = { url, ...opts };
            return { ok, json: () => config };
        }
    });
    return { ...calls, saved };
}

const first = await load();
assert(first.started);
assert.equal(first.fetch.url, '/webui.json');
assert.equal(first.fetch.cache, 'no-store');
assert.equal(first.fetch.credentials, 'same-origin');
assert.equal(first.fetch.mode, 'same-origin');
assert.equal(first.fetch.redirect, 'error');
assert.equal(first.fetch.headers['X-AriaNg-Bootstrap'], '1');
assert.equal(first.url, endpoint);
assert.equal(first.frame.method, 'aria2.getVersion');
assert(first.frame.params[0] === 'token:' + secret);
assert(!JSON.stringify(first.saved).includes(secret) && !first.saved.secret);
assert.equal(first.logs.length, 0);

const old = { ...first.saved, theme: 'dark', rpcAlias: 'My server', secret: btoa(secret),
    extendRpcServers: [{ rpcHost: 'other.example.com', secret: btoa('another') }] };
const rotated = randomBytes(32).toString('hex');
for (const options of [old, { ...old, protocol: 'https', rpcPort: 6800 }, { ...old, protocol: 'https' }]) {
    const next = await load(options, { domain, secret: rotated });
    assert.equal(next.url, endpoint);
    assert(next.frame.params[0] === 'token:' + rotated);
    assert.deepEqual(next.saved, { ...old, secret: '' });
    const again = await load(next.saved);
    assert.equal(again.writes, 0);
    assert(again.frame.params[0] === 'token:' + secret);
}
const custom = await load({ ...first.saved, rpcHost: 'elsewhere.example.com' });
assert.equal(custom.writes, 0);
assert(!JSON.stringify(custom.frame).includes(secret));
assert(!(await load(null, { domain: 'other.example.com', secret })).started);
assert(!(await load(null, { domain, secret: '' })).started);
assert(!(await load(null, {}, false)).started);
console.log('AriaNg 启动测试通过。');
