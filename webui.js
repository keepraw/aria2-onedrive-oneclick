// Loaded after the bundled AriaNg scripts, before Angular starts the RPC services.
(async function () {
    'use strict';

    try {
        if (location.protocol !== 'https:' || location.port) throw new Error();
        const response = await fetch('/webui.json', {
            mode: 'same-origin',
            credentials: 'same-origin',
            redirect: 'error',
            cache: 'no-store',
            headers: { 'X-AriaNg-Bootstrap': '1' }
        });
        if (!response.ok) throw new Error();
        const { domain, secret } = await response.json();
        if (domain !== location.hostname || typeof secret !== 'string' || !secret) throw new Error();

        const app = angular.module('ariaNg');
        const endpoint = 'wss://' + domain + ':443/jsonrpc';

        // AriaNg normally saves the secret in its options and includes RPC bodies
        // in debug logs. Supply it only to the current site's WSS client in memory.
        app.decorator('ariaNgLogService', ['$delegate', function (log) {
            log.setEnableDebugLog = angular.noop;
            return log;
        }]);
        function configure(settings, storage, constants) {
            // Let AriaNg create its complete defaults and choose the language first.
            const url = settings.getCurrentRpcUrl();
            const defaults = url === 'https://' + domain + ':6800/jsonrpc';
            const legacy = url === 'https://' + domain + ':443/jsonrpc';
            if (defaults || legacy || url === endpoint) {
                const options = storage.get(constants.optionStorageKey);
                if (url !== endpoint || options.secret) {
                    // Keep aliases, history, other servers and UI preferences.
                    options.protocol = 'wss';
                    options.rpcPort = '443';
                    options.secret = '';
                    storage.set(constants.optionStorageKey, options);
                }
                if (settings.getCurrentRpcUrl() !== endpoint) throw new Error();
                settings.getCurrentRpcSecret = () => secret;
            }
            return settings;
        }
        app.decorator('ariaNgSettingService', ['$delegate', 'ariaNgStorageService', 'ariaNgConstants', configure]);
        angular.bootstrap(document.documentElement, ['ariaNg']);
    } catch {
        document.body.textContent = 'AriaNg 启动失败。请检查浏览器的站点存储权限和服务器配置，然后刷新页面。';
    }
}());
