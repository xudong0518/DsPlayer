/*
 * netdisk.js —— dr3 网盘分享工具类（夸克/UC/百度/阿里/移动）
 * 用法：import { detectShare, listShare, getDownload } from './lib/netdisk.js';
 *       const r = await listShare(shareUrl, { request, code });
 * request 注入 dr3 全局 request（签名 request(url, opts) -> 响应文本或
 * {content, headers}）；不注入时用 globalThis.request。
 * 不内置任何账号凭据：分享提取码由调用方传入，登录态 Cookie 由用户
 * 自有流程提供（opts.cookie）。各家走公开分享接口，真链验收待真机。
 */

const PROVIDERS = [
  { id: 'quark', name: '夸克网盘', re: /pan\.quark\.cn\/s\/([A-Za-z0-9]+)/ },
  { id: 'uc', name: 'UC网盘', re: /pan\.uc\.cn\/s\/([A-Za-z0-9]+)/ },
  { id: 'baidu', name: '百度网盘', re: /pan\.baidu\.com\/(?:s\/1?|share\/init\?surl=)([A-Za-z0-9_-]+)/ },
  { id: 'aliyun', name: '阿里云盘', re: /(?:alipan|aliyundrive)\.com\/s\/([A-Za-z0-9]+)/ },
  { id: 'caiyun', name: '移动云盘', re: /(?:yun|caiyun)\.139\.com\/(?:shareweb\/#\/w\/i\/|share\/)([A-Za-z0-9]+)/ },
];

export function detectShare(url) {
  const u = String(url || '');
  for (const p of PROVIDERS) {
    const m = u.match(p.re);
    if (m) {
      const code = (u.match(/[?&#](?:pwd|code|password)=([A-Za-z0-9]{4,8})/) || [])[1] || '';
      return { provider: p.id, name: p.name, id: m[1], code };
    }
  }
  return null;
}

async function call(req, url, opts = {}) {
  const r = await req(url, opts);
  const text = typeof r === 'string' ? r : (r && r.content) || '';
  let json = null;
  try { json = JSON.parse(text); } catch (_) { /* 非 JSON 保留 text */ }
  return { text, json, headers: (r && r.headers) || {} };
}

function fileOf(f) {
  return {
    id: String(f.fid || f.file_id || f.fs_id || f.id || ''),
    name: f.file_name || f.name || f.server_filename || '',
    size: Number(f.size || f.file_size || 0),
    isDir: !!(f.dir || f.is_dir || f.type === 'folder' || f.isdir),
    raw: f,
  };
}

async function listQuarkLike(req, host, pr, share, code) {
  const base = `https://${host}/1/clouddrive/share/sharepage`;
  const tok = await call(req, `${base}/token?pr=${pr}&fr=pc`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ pwd_id: share.id, passcode: code || share.code || '' }),
  });
  const stoken = tok.json && tok.json.data && tok.json.data.stoken;
  if (!stoken) throw new Error(`${share.name}分享令牌获取失败（提取码错误或分享失效）`);
  const detail = await call(req,
    `${base}/detail?pr=${pr}&fr=pc&pwd_id=${share.id}&stoken=${encodeURIComponent(stoken)}&pdir_fid=0&_page=1&_size=100&_fetch_banner=0&_fetch_share=0&_fetch_total=1`,
    { headers: { 'Content-Type': 'application/json' } });
  const list = (detail.json && detail.json.data && detail.json.data.list) || [];
  return { files: list.map(fileOf), token: stoken };
}

async function listAliyun(req, share, code) {
  const tok = await call(req, 'https://api.alipan.com/v2/share_link/get_share_token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ share_id: share.id, share_pwd: code || share.code || '' }),
  });
  const token = tok.json && tok.json.share_token;
  if (!token) throw new Error('阿里云盘分享令牌获取失败（提取码错误或分享失效）');
  const list = await call(req, 'https://api.alipan.com/adrive/v3/file/list_by_share', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-share-token': token },
    body: JSON.stringify({ share_id: share.id, parent_file_id: 'root', limit: 100, order_by: 'name', order_direction: 'ASC' }),
  });
  return { files: ((list.json && list.json.items) || []).map(fileOf), token };
}

async function listBaidu(req, share, code, cookie) {
  const pwd = code || share.code || '';
  const url = `https://pan.baidu.com/share/list?root=1&surl=${share.id}` +
    (pwd ? `&pwd=${encodeURIComponent(pwd)}` : '') + '&page=1&num=100&order=time';
  const r = await call(req, url, { headers: cookie ? { Cookie: cookie } : {} });
  const list = (r.json && r.json.list) || [];
  if (!list.length) {
    throw new Error('百度网盘分享列表为空（可能需要登录 Cookie 或提取码）');
  }
  return { files: list.map(fileOf), token: '' };
}

async function listCaiyun(req, share, code) {
  const r = await call(req,
    'https://caiyun-njs.yun.139.com/yun-share/richlifeApp/devapp/IOutLink/getOutLinkInfoV6',
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ linkID: share.id, passwd: code || share.code || '' }),
    });
  const data = (r.json && r.json.data) || {};
  const list = data.coOutLinkResp || data.fileList || [];
  if (!list.length) throw new Error('移动云盘分享列表为空（提取码错误或分享失效）');
  return {
    files: list.map((f) => fileOf({
      id: f.contentID || f.id, name: f.contentName || f.name,
      size: f.contentSize || f.size, is_dir: f.isFolder,
    })),
    token: '',
  };
}

export async function listShare(url, opts = {}) {
  const share = detectShare(url);
  if (!share) throw new Error('无法识别的网盘分享链接：' + url);
  const req = opts.request || globalThis.request;
  if (typeof req !== 'function') throw new Error('netdisk 需要注入 request 函数');
  let out;
  switch (share.provider) {
    case 'quark': out = await listQuarkLike(req, 'drive-pc.quark.cn', 'ucpro', share, opts.code); break;
    case 'uc': out = await listQuarkLike(req, 'drive.uc.cn', 'UCBrowser', share, opts.code); break;
    case 'aliyun': out = await listAliyun(req, share, opts.code); break;
    case 'baidu': out = await listBaidu(req, share, opts.code, opts.cookie); break;
    case 'caiyun': out = await listCaiyun(req, share, opts.code); break;
    default: throw new Error('未支持的网盘：' + share.provider);
  }
  return { provider: share.provider, name: share.name, id: share.id, ...out };
}

/** 取直链：夸克/UC/阿里走分享下载接口；百度/移动需登录态时明示。 */
export async function getDownload(url, file, opts = {}) {
  const share = detectShare(url);
  if (!share) throw new Error('无法识别的网盘分享链接：' + url);
  const req = opts.request || globalThis.request;
  if (share.provider === 'quark' || share.provider === 'uc') {
    const host = share.provider === 'quark' ? 'drive-pc.quark.cn' : 'drive.uc.cn';
    const pr = share.provider === 'quark' ? 'ucpro' : 'UCBrowser';
    const { token } = await listShare(url, opts);
    const r = await call(req, `https://${host}/1/clouddrive/file/download?pr=${pr}&fr=pc`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', ...(opts.cookie ? { Cookie: opts.cookie } : {}) },
      body: JSON.stringify({ fids: [file.id], pwd_id: share.id, stoken: token }),
    });
    const d = r.json && r.json.data && r.json.data[0];
    if (!d || !d.download_url) throw new Error(`${share.name}直链获取失败（可能需要登录 Cookie）`);
    return { url: d.download_url, headers: opts.cookie ? { Cookie: opts.cookie } : {} };
  }
  if (share.provider === 'aliyun') {
    const { token } = await listShare(url, opts);
    const r = await call(req, 'https://api.alipan.com/v2/file/get_share_link_download_url', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'x-share-token': token },
      body: JSON.stringify({ share_id: share.id, file_id: file.id }),
    });
    const u = r.json && (r.json.download_url || r.json.url);
    if (!u) throw new Error('阿里云盘直链获取失败');
    return { url: u, headers: {} };
  }
  throw new Error(`${share.name}直链需登录态转存后获取，工具类不内置凭据`);
}

export default { detectShare, listShare, getDownload };
