// 在本地 Node 进程内注入凭据，Magpie 不接触密钥。stdout 只留给 MCP。
import { readFileSync } from 'node:fs';

const url = 'http://127.0.0.1:8141/jsonrpc';
function fail(message) {
    console.error('aria2-mcp: ' + message);
    process.exit(1);
}

let secret;
try {
    secret = readFileSync('rpc.secret', 'utf8').replace(/\n$/, '');
} catch {
    fail('无法读取 RPC 密钥，请核对 Magpie 运行账号和 MCP 安装状态。');
}
if (!secret || /[\s\0]/.test(secret)) fail('RPC 密钥格式无效，请由管理员重新同步。');

// 上游 connect 只建立 stdio 连接。先确认实际 RPC 可用，不跟随重定向或输出响应体。
try {
    const response = await fetch(url, {
        method: 'POST', redirect: 'error', signal: AbortSignal.timeout(5000),
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ jsonrpc: '2.0', id: 'keepraw', method: 'aria2.getVersion', params: ['token:' + secret] })
    });
    if (!response.ok) fail('8141 返回 HTTP ' + response.status + '，请核对服务及密钥。');
    const reply = await response.json();
    if (reply?.id !== 'keepraw' || !reply.result?.version) fail('RPC 认证或响应异常，请核对服务及密钥。');
} catch {
    fail('无法连接本机 8141 或响应无效，请检查下载服务和网络命名空间。');
}
process.env.ARIA2_RPC_URL = url;
// 上游会移除一次 token: 前缀，兼容密钥本身以 token: 开头的旧实例。
process.env.ARIA2_RPC_SECRET = 'token:' + secret;
