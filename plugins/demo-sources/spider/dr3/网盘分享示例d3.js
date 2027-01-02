/*
 * @header({
 *   title: '网盘分享示例[DR3]',
 *   lang: 'dr3',
 *   host: 'https://pan.quark.cn',
 *   searchable: 0, filterable: 0, quickSearch: 0,
 *   version: '1.0.0',
 * })
 * netdisk.js 示例源：extend 填分享链接（可带 ?pwd=提取码），
 * home 列分类、category 列分享文件、detail 单集、play 取直链。
 * 演示本地相对 import：./lib/netdisk.js（宿主预扫描注册）。
 */
import { detectShare, listShare, getDownload } from './lib/netdisk.js';

let SHARE = '';
const _m = {
  meta: { title: '网盘分享示例[DR3]', host: 'https://pan.quark.cn' },
  async init(ctx, extend) { if (typeof extend === 'string' && extend.trim()) SHARE = extend.trim(); },
  async home(ctx) {
    const s = detectShare(SHARE);
    return {
      class: [{ type_id: 'share', type_name: s ? s.name + '分享' : '未配置分享链接' }],
      list: [],
    };
  },
  async category(ctx, tid, pg) {
    if (!SHARE) return { list: [], page: 1, pagecount: 1 };
    const r = await listShare(SHARE, { request: ctx.request });
    return {
      list: r.files.filter((f) => !f.isDir).map((f) => ({
        vod_id: f.id, vod_name: f.name, vod_remarks: r.name,
      })),
      page: pg || 1, pagecount: 1,
    };
  },
  async detail(ctx, id) {
    const r = await listShare(SHARE, { request: ctx.request });
    const f = r.files.find((x) => x.id === id) || r.files[0];
    if (!f) return { list: [] };
    return {
      list: [{
        vod_id: f.id, vod_name: f.name,
        vod_play_from: r.name,
        vod_play_url: '播放$' + f.id,
      }],
    };
  },
  async search(ctx, wd) { return { list: [] }; },
  async play(ctx, flag, id) {
    const d = await getDownload(SHARE, { id }, { request: ctx.request });
    return { parse: 0, url: d.url, header: d.headers };
  },
};
export default _m;
