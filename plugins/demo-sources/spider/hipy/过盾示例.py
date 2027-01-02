# WebView 过盾取页示例（py）：self.webview_fetch() 经宿主真 WebView 过
# JS 挑战，返回 {content, final_url, cookie, user_agent}，cookie/ua 已
# 自动写入本源 Session，后续 self.fetch() 复用。换 HOST 与解析即可套站。
import re

from base.spider import Spider as BaseSpider

HOST = "https://example.com"


class Spider(BaseSpider):
    def homeContent(self, filter):
        data = self.webview_fetch(HOST + "/")
        m = re.search(r"<title>([^<]*)</title>", data.get("content", ""), re.I)
        title = m.group(1) if m else "过盾成功"
        return {"class": [{"type_id": "home", "type_name": title}], "list": []}

    def categoryContent(self, tid, pg, filter, extend):
        return {"list": [], "page": pg, "pagecount": 1}

    def detailContent(self, ids):
        return {"list": []}

    def searchContent(self, key, quick, pg="1"):
        return {"list": []}

    def playerContent(self, flag, id, vipFlags):
        return {"parse": 0, "url": id}
