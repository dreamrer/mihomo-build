import unittest

from router_pkg_name import names

PY = {"快连": "kuailian", "快连VPN": "kuailianVPN"}.get


def n(app, en=""):
    return names(app, en, lambda s: PY(s) or "")


class T(unittest.TestCase):
    def test_english_brand_unchanged(self):
        self.assertEqual(n("CoreTest", "Other"), ("coretest", ""))
        self.assertEqual(n("Rhodes Island"), ("rhodesisland", ""))
        self.assertEqual(n("FG🐶", "FG Dog"), ("fg", ""))

    def test_chinese_uses_english_name(self):
        self.assertEqual(n("快连", "QuickLian"), ("quicklian", "mihomo, kuailian"))
        self.assertEqual(n("快连VPN", "Quick Lian"), ("quicklian", "vpn, kuailianvpn"))

    def test_chinese_without_english_uses_pinyin(self):
        self.assertEqual(n("快连"), ("kuailian", "mihomo"))
        self.assertEqual(n("快连", "Apex"), ("kuailian", "mihomo"))
        self.assertEqual(n("快连VPN"), ("kuailianvpn", "vpn"))

    def test_fallback_and_no_self_replace(self):
        self.assertEqual(n("🐶"), ("apex", "mihomo"))
        self.assertEqual(n("米", "mihomo"), ("mihomo", ""))
        self.assertEqual(n(""), ("apex", "mihomo"))


if __name__ == "__main__":
    unittest.main()
