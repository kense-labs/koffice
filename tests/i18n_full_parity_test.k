import std;
import koffice_i18n;

fn test_i18n_270_keys_full_zh_en_parity_and_uniqueness() {
    let n = i18n::key_count();
    assert(n >= 260);
    assert(n == 270);

    for i in n {
        let k = i18n::key_at(i);
        assert(k.len > 0);
        let zh = i18n::msg(i18n::LOCALE_ZH_CN, k);
        let en = i18n::msg(i18n::LOCALE_EN_US, k);
        // Every key MUST have non-empty translations in BOTH locales and never fall back to key!
        assert(zh.len > 0);
        assert(en.len > 0);
        assert(zh != k);
        assert(en != k);
        // Verify zero duplicate keys across the entire 270-entry catalog
        var j = i + 1;
        while j < n {
            assert(k != i18n::key_at(j));
            j++;
        }
    }

    // Spot-check domain keys across all 6 categories
    assert(i18n::msg(i18n::LOCALE_ZH_CN, "doc.review.trackChanges") == "修订模式");
    assert(i18n::msg(i18n::LOCALE_EN_US, "doc.review.trackChanges") == "Track Changes");
    assert(i18n::msg(i18n::LOCALE_ZH_CN, "sheet.err.spill") == "溢出区域被阻塞");
    assert(i18n::msg(i18n::LOCALE_EN_US, "sheet.err.spill") == "Spill range obstructed");
    assert(i18n::msg(i18n::LOCALE_ZH_CN, "slide.show.presenterView") == "演讲者视图");
    assert(i18n::msg(i18n::LOCALE_ZH_CN, "markdown.warn.unsafeUrl") == "已拦截不安全链接协议");
    assert(i18n::msg(i18n::LOCALE_ZH_CN, "pdf.evidence.overlay") == "证据溯源层");
    assert(i18n::msg(i18n::LOCALE_EN_US, "pdf.evidence.overlay") == "Evidence Overlay");
}
