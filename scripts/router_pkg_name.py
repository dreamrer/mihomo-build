#!/usr/bin/env python3
"""路由器包名。用法: router_pkg_name.py <App 名> <英文名>  → 输出两行:包名、要顶替的旧包名(逗号分隔,没有则为空)。

包名只能用小写英文、数字和 -。原来直接把 App 名里的其它字符删掉:中文名删完是空的,全都退回
"mihomo"(看不出品牌,两个中文品牌还重名);"快连VPN" 只剩 "vpn"。现在名字里有中文 / 俄文这类字母时
用英文名,没填再用拼音。纯英文的品牌不变 —— 改了名,已装的路由器就升级不上来。
"""
import re
import sys


def clean(s):
    return re.sub(r"[^a-z0-9-]", "", (s or "").lower()).strip("-")


def pinyin(s):
    from pypinyin import lazy_pinyin
    return "".join(lazy_pinyin(s))


def names(app_name, en_name, to_pinyin=pinyin):
    old = re.sub(r"[^a-z0-9-]", "", (app_name or "").lower()) or "mihomo"
    foreign = any(c.isalpha() and ord(c) > 127 for c in app_name or "")
    if not foreign and clean(app_name):
        return old, ""
    en = clean(en_name)
    if en == "apex":  # 没填英文名时的默认值,不算品牌名
        en = ""
    py = clean(to_pinyin(app_name or ""))
    new = en or py or "apex"
    # 旧包名 = 原来的规则 + 拼音(后来才补填英文名的,之前打的是拼音包)。
    olds = [o for o in dict.fromkeys([old, py]) if o and o != new]
    return new, ", ".join(olds)


if __name__ == "__main__":
    new, old = names(*(sys.argv[1:3] + ["", ""])[:2])
    print(new)
    print(old)
