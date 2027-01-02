/*
 * @header({
 *   title: '过盾示例[DR3]',
 *   lang: 'dr3',
 *   host: 'https://example.com',
 *   searchable: 0, filterable: 0, quickSearch: 0,
 *   version: '1.0.0',
 * })
 * WebView 过盾取页示例：request({webview:true}) 经宿主真 WebView 过
 * JS 挑战，回传 HTML + Cookie/UA（headers.cookie / headers['user-agent']）
 * 供后续普通 request 复用。把 host 换成目标站、按站结构改解析即可。
 */
const HOST = 'https://example.com';
async function fetchPage(ctx, url) {
  const r = await ctx.request(url, { webview: true, timeout: 45000 });
  const html = typeof r === 'string' ? r : (r && r.content) || '';
  if (!html) throw new Error('过盾取页失败：' + JSON.stringify(r && r.headers || {}));
  return html;
}
const _m = {
  meta: { title: '过盾示例[DR3]', host: HOST },
  async home(ctx) {
    const html = await fetchPage(ctx, HOST + '/');
    const title = (html.match(/<title>([^<]*)<\/title>/i) || [])[1] || '过盾成功';
    return { class: [{ type_id: 'home', type_name: title }], list: [] };
  },
  async category(ctx, tid, pg) { return { list: [], page: pg || 1, pagecount: 1 }; },
  async detail(ctx, id) { return { list: [] }; },
  async search(ctx, wd) { return { list: [] }; },
  async play(ctx, flag, id) { return { parse: 0, url: id }; },
};
export default _m;
