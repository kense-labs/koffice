// KOffice full bilingual i18n message catalog: default zh-CN + 100% 1:1 en-US parity
// covering Chrome, Document, Spreadsheet, Presentation, Markdown, and PDF surfaces (270 keys).
// Stored as 3 flat newline-delimited static UTF-8 tables for instant compilation & O(1) memory footprint.
namespace i18n;
import std;

const LOCALE_ZH_CN: i64 = 0;
const LOCALE_EN_US: i64 = 1;
const CATALOG_COUNT: i64 = 270;

fn resolve_locale(tag: const u8[:]) -> i64 {
    if tag == "en-US" || tag == "en" { return LOCALE_EN_US; }
    return LOCALE_ZH_CN;
}

const KEYS_BLOB: const u8[:] = "ribbon.home\nribbon.insert\nribbon.pageLayout\nribbon.references\nribbon.formulas\nribbon.data\nribbon.design\nribbon.transitions\nribbon.animations\nribbon.slideshow\nribbon.review\nribbon.view\nribbon.picture\nribbon.textBox\nribbon.connector\nribbon.tableDesign\nribbon.tableLayout\nribbon.pageChrome\nstatus.saved\nstatus.saving\nstatus.dirty\nstatus.error\nstatus.readonly\nstatus.syncing\nstatus.synced\nstatus.offline\naction.undo\naction.redo\naction.save\naction.saveAs\naction.open\naction.close\naction.new\naction.print\naction.exportPdf\naction.cut\naction.copy\naction.paste\naction.pastePlain\naction.selectAll\naction.delete\naction.find\naction.replace\naction.replaceAll\naction.zoomIn\naction.zoomOut\naction.zoomReset\naction.collapseRibbon\naction.expandRibbon\naction.toggleTheme\naction.switchLocale\naction.confirm\naction.cancel\naction.apply\naction.reset\nchrome.tab.close\nchrome.tab.new\nchrome.dialog.findTitle\nchrome.dialog.pageSetupTitle\nchrome.dialog.insertTableTitle\nchrome.dialog.insertLinkTitle\nchrome.dialog.formatCellsTitle\nchrome.pane.outline\nchrome.pane.review\ndoc.font.family\ndoc.font.size\ndoc.font.bold\ndoc.font.italic\ndoc.font.underline\ndoc.font.strike\ndoc.font.superscript\ndoc.font.subscript\ndoc.font.color\ndoc.font.highlight\ndoc.font.clearFormat\ndoc.para.alignLeft\ndoc.para.alignCenter\ndoc.para.alignRight\ndoc.para.justify\ndoc.para.lineSpacing\ndoc.para.bullets\ndoc.para.numbering\ndoc.para.indentInc\ndoc.para.indentDec\ndoc.style.normal\ndoc.style.heading1\ndoc.style.heading2\ndoc.style.heading3\ndoc.style.quote\ndoc.insert.table\ndoc.insert.picture\ndoc.insert.hyperlink\ndoc.insert.bookmark\ndoc.insert.pageBreak\ndoc.insert.sectionBreak\ndoc.insert.header\ndoc.insert.footer\ndoc.insert.pageNumber\ndoc.insert.comment\ndoc.page.margins\ndoc.page.orientation\ndoc.page.portrait\ndoc.page.landscape\ndoc.page.size\ndoc.page.columns\ndoc.page.color\ndoc.page.watermark\ndoc.ref.toc\ndoc.ref.footnote\ndoc.ref.endnote\ndoc.ref.citation\ndoc.ref.bibliography\ndoc.ref.mailMerge\ndoc.review.trackChanges\ndoc.review.acceptChange\ndoc.review.rejectChange\ndoc.review.wordCount\ndoc.view.ruler\nsheet.formulaBar\nsheet.nameBox\nsheet.fn.sum\nsheet.fn.average\nsheet.fn.count\nsheet.fn.min\nsheet.fn.max\nsheet.fn.if\nsheet.fn.vlookup\nsheet.fn.sumif\nsheet.fn.subtotal\nsheet.fn.recalculate\nsheet.data.sortAsc\nsheet.data.sortDesc\nsheet.data.autoFilter\nsheet.data.clearFilter\nsheet.data.validation\nsheet.data.pivotTable\nsheet.data.removeDupes\nsheet.cell.merge\nsheet.cell.unmerge\nsheet.cell.wrapText\nsheet.cell.borders\nsheet.cell.fillColor\nsheet.cell.condFormat\nsheet.num.general\nsheet.num.number\nsheet.num.currency\nsheet.num.percent\nsheet.num.date\nsheet.num.incDecimal\nsheet.num.decDecimal\nsheet.row.insert\nsheet.row.delete\nsheet.row.height\nsheet.col.insert\nsheet.col.delete\nsheet.col.width\nsheet.tab.add\nsheet.tab.rename\nsheet.tab.copy\nsheet.tab.move\nsheet.tab.delete\nsheet.view.freezePanes\nsheet.view.gridlines\nsheet.view.headings\nsheet.namedRange\nsheet.err.spill\nsheet.err.cycle\nsheet.printArea\nslide.new\nslide.duplicate\nslide.delete\nslide.reset\nslide.layout\nslide.layout.title\nslide.layout.content\nslide.layout.twoCol\nslide.layout.blank\nslide.theme\nslide.master\nslide.background\nslide.insert.shape\nslide.insert.textBox\nslide.insert.image\nslide.insert.table\nslide.insert.chart\nslide.insert.connector\nslide.arrange.alignLeft\nslide.arrange.alignCenter\nslide.arrange.alignRight\nslide.arrange.distributeH\nslide.arrange.distributeV\nslide.arrange.group\nslide.arrange.ungroup\nslide.arrange.bringFront\nslide.arrange.sendBack\nslide.arrange.rotate\nslide.trans.none\nslide.trans.fade\nslide.trans.push\nslide.trans.wipe\nslide.trans.morph\nslide.trans.duration\nslide.anim.appear\nslide.anim.fadeIn\nslide.anim.flyIn\nslide.anim.trigger\nslide.show.fromStart\nslide.show.fromCurrent\nslide.show.presenterView\nslide.notes\nmarkdown.mode.visual\nmarkdown.mode.source\nmarkdown.mode.split\nmarkdown.fmt.h1\nmarkdown.fmt.h2\nmarkdown.fmt.h3\nmarkdown.fmt.bold\nmarkdown.fmt.italic\nmarkdown.fmt.strike\nmarkdown.fmt.inlineCode\nmarkdown.fmt.codeBlock\nmarkdown.fmt.quote\nmarkdown.fmt.bulletList\nmarkdown.fmt.orderedList\nmarkdown.fmt.taskList\nmarkdown.fmt.link\nmarkdown.fmt.image\nmarkdown.fmt.table\nmarkdown.fmt.hr\nmarkdown.fmt.math\nmarkdown.view.syncScroll\nmarkdown.view.toc\nmarkdown.warn.unsafeUrl\nmarkdown.status.words\npdf.viewer.save\npdf.viewer.export\npdf.viewer.print\npdf.viewer.fitWidth\npdf.viewer.fitPage\npdf.viewer.actualSize\npdf.nav.prevPage\npdf.nav.nextPage\npdf.nav.firstPage\npdf.nav.lastPage\npdf.nav.thumbnails\npdf.nav.outline\npdf.org.title\npdf.org.rotateLeft\npdf.org.rotateRight\npdf.org.deletePage\npdf.org.reorder\npdf.org.extract\npdf.org.insertBlank\npdf.search.placeholder\npdf.search.matchCase\npdf.search.wholeWord\npdf.annot.highlight\npdf.annot.underline\npdf.annot.squiggly\npdf.annot.strikeout\npdf.annot.freeText\npdf.annot.note\npdf.annot.ink\npdf.annot.stamp\npdf.annot.signature\npdf.form.fill\npdf.redact.propose\npdf.redact.apply\npdf.evidence.overlay\npdf.evidence.jumpBbox";
const ZH_BLOB: const u8[:] = "开始\n插入\n页面布局\n引用\n公式\n数据\n设计\n切换\n动画\n幻灯片放映\n审阅\n视图\n图片格式\n文本框\n连接线\n表格设计\n表格布局\n页眉和页脚\n已保存\n保存中...\n未保存\n保存失败\n只读模式\n协同同步中\n已协同同步\n离线工作\n撤销\n重做\n保存\n另存为\n打开\n关闭\n新建\n打印\n导出 PDF\n剪切\n复制\n粘贴\n仅粘贴文本\n全选\n删除\n查找\n替换\n全部替换\n放大\n缩小\n重置缩放\n折叠功能区\n展开功能区\n切换深浅主题\n切换语言\n确定\n取消\n应用\n重置\n关闭标签页\n新建标签页\n查找和替换\n页面设置\n插入表格\n插入超链接\n设置单元格格式\n文档大纲\n批注与修订\n字体\n字号\n加粗\n斜体\n下划线\n删除线\n上标\n下标\n字体颜色\n突出显示\n清除格式\n左对齐\n居中对齐\n右对齐\n两端对齐\n行距\n项目符号\n编号列表\n增加缩进\n减少缩进\n正文\n标题 1\n标题 2\n标题 3\n引用样式\n表格\n图片\n超链接\n书签\n分页符\n分节符\n页眉\n页脚\n页码\n新建批注\n页边距\n纸张方向\n纵向\n横向\n纸张大小\n分栏\n页面颜色\n水印\n目录\n插入脚注\n插入尾注\n插入引文\n参考文献\n邮件合并\n修订模式\n接受修订\n拒绝修订\n字数统计\n标尺\n公式栏\n名称框\n求和\n平均值\n计数\n最小值\n最大值\n条件判断\n垂直查找\n条件求和\n分类汇总\n立即重算\n升序排序\n降序排序\n自动筛选\n清除筛选\n数据验证\n数据透视表\n删除重复项\n合并单元格\n取消合并\n自动换行\n边框\n填充颜色\n条件格式\n常规\n数值\n货币\n百分比\n日期\n增加小数位\n减少小数位\n插入行\n删除行\n行高\n插入列\n删除列\n列宽\n新建工作表\n重命名工作表\n复制工作表\n移动工作表\n删除工作表\n冻结窗格\n网格线\n行列标题\n名称管理器\n溢出区域被阻塞\n检测到循环引用\n打印区域\n新建幻灯片\n复制幻灯片\n删除幻灯片\n重置版式\n版式\n标题幻灯片\n标题和内容\n两栏内容\n空白\n主题样式\n幻灯片母版\n设置背景格式\n形状\n文本框\n图片\n表格\n图表\n连接线\n左对齐对象\n水平居中\n右对齐对象\n横向分布\n纵向分布\n组合\n取消组合\n置于顶层\n置于底层\n旋转对象\n无切换\n淡出\n推进\n擦除\n平滑\n持续时间\n出现\n淡入\n飞入\n触发方式\n从头开始放映\n从当前幻灯片放映\n演讲者视图\n演讲者备注\n可视化\n源码\n分栏\n一级标题\n二级标题\n三级标题\n粗体\n斜体\n删除线\n行内代码\n代码块\n引用块\n无序列表\n有序列表\n任务列表\n链接\n图片\n表格\n分隔线\n数学公式\n同步滚动\n大纲目录\n已拦截不安全链接协议\n字数\n保存\n导出 PDF\n打印\n适合宽度\n适合页面\n实际大小\n上一页\n下一页\n首页\n末页\n缩略图\n书签目录\n页面管理\n逆时针旋转\n顺时针旋转\n删除页面\n调整页序\n提取页面\n插入空白页\n在文档中搜索\n区分大小写\n全词匹配\n高亮\n下划线批注\n波浪线\n删除线批注\n自由文本\n便签批注\n手绘墨迹\n图章\n电子签名\n填写表单\n建议脱敏\n应用脱敏\n证据溯源层\n定位证据框";
const EN_BLOB: const u8[:] = "Home\nInsert\nPage Layout\nReferences\nFormulas\nData\nDesign\nTransitions\nAnimations\nSlide Show\nReview\nView\nPicture\nText Box\nConnector\nTable Design\nTable Layout\nHeader & Footer\nSaved\nSaving...\nUnsaved changes\nSave failed\nRead-only\nSyncing\nSynced\nOffline\nUndo\nRedo\nSave\nSave As\nOpen\nClose\nNew\nPrint\nExport PDF\nCut\nCopy\nPaste\nPaste Plain Text\nSelect All\nDelete\nFind\nReplace\nReplace All\nZoom In\nZoom Out\nReset Zoom\nCollapse Ribbon\nExpand Ribbon\nToggle Theme\nSwitch Language\nConfirm\nCancel\nApply\nReset\nClose Tab\nNew Tab\nFind and Replace\nPage Setup\nInsert Table\nInsert Hyperlink\nFormat Cells\nDocument Outline\nComments & Revisions\nFont Family\nFont Size\nBold\nItalic\nUnderline\nStrikethrough\nSuperscript\nSubscript\nFont Color\nText Highlight\nClear Formatting\nAlign Left\nAlign Center\nAlign Right\nJustify\nLine Spacing\nBulleted List\nNumbered List\nIncrease Indent\nDecrease Indent\nNormal\nHeading 1\nHeading 2\nHeading 3\nQuote Style\nTable\nPicture\nHyperlink\nBookmark\nPage Break\nSection Break\nHeader\nFooter\nPage Number\nNew Comment\nMargins\nOrientation\nPortrait\nLandscape\nPaper Size\nColumns\nPage Color\nWatermark\nTable of Contents\nInsert Footnote\nInsert Endnote\nInsert Citation\nBibliography\nMail Merge\nTrack Changes\nAccept Change\nReject Change\nWord Count\nRuler\nFormula Bar\nName Box\nSum\nAverage\nCount\nMin\nMax\nIF Condition\nVLOOKUP\nSUMIF\nSUBTOTAL\nRecalculate Now\nSort Ascending\nSort Descending\nAuto Filter\nClear Filter\nData Validation\nPivot Table\nRemove Duplicates\nMerge Cells\nUnmerge Cells\nWrap Text\nBorders\nFill Color\nConditional Formatting\nGeneral\nNumber\nCurrency\nPercentage\nDate\nIncrease Decimal\nDecrease Decimal\nInsert Row\nDelete Row\nRow Height\nInsert Column\nDelete Column\nColumn Width\nNew Sheet\nRename Sheet\nDuplicate Sheet\nMove Sheet\nDelete Sheet\nFreeze Panes\nGridlines\nHeadings\nName Manager\nSpill range obstructed\nCircular reference detected\nPrint Area\nNew Slide\nDuplicate Slide\nDelete Slide\nReset Layout\nLayout\nTitle Slide\nTitle and Content\nTwo Content\nBlank\nTheme\nSlide Master\nFormat Background\nShape\nText Box\nImage\nTable\nChart\nConnector\nAlign Left\nAlign Center\nAlign Right\nDistribute Horizontally\nDistribute Vertically\nGroup\nUngroup\nBring to Front\nSend to Back\nRotate\nNone\nFade\nPush\nWipe\nMorph\nDuration\nAppear\nFade In\nFly In\nTrigger\nFrom Beginning\nFrom Current Slide\nPresenter View\nSpeaker Notes\nVisual\nSource\nSplit\nHeading 1\nHeading 2\nHeading 3\nBold\nItalic\nStrikethrough\nInline Code\nCode Block\nBlockquote\nBullet List\nOrdered List\nTask List\nLink\nImage\nTable\nHorizontal Rule\nMath Formula\nSync Scroll\nOutline TOC\nBlocked unsafe URL scheme\nWords\nSave\nExport PDF\nPrint\nFit Width\nFit Page\nActual Size\nPrevious Page\nNext Page\nFirst Page\nLast Page\nThumbnails\nBookmarks\nPage Organizer\nRotate Left\nRotate Right\nDelete Page\nReorder Pages\nExtract Pages\nInsert Blank Page\nSearch in document\nMatch Case\nWhole Word\nHighlight\nUnderline\nSquiggly\nStrikeout\nFree Text\nSticky Note\nInk Draw\nStamp\nSignature\nFill Form\nPropose Redaction\nApply Redactions\nEvidence Overlay\nJump to Evidence Box";

fn nth_line(blob: const u8[:], target_idx: i64) -> const u8[:] {
    if target_idx < 0 { return ""; }
    var cur = 0;
    var start = 0;
    for i in blob.len {
        if blob[i] == '\n' {
            if cur == target_idx { return blob[start..i]; }
            cur++;
            start = i + 1;
        }
    }
    if cur == target_idx { return blob[start..blob.len]; }
    return "";
}

fn key_count() -> i64 {
    return CATALOG_COUNT;
}

fn key_at(idx: i64) -> const u8[:] {
    if idx < 0 || idx >= CATALOG_COUNT { return ""; }
    return nth_line(KEYS_BLOB, idx);
}

fn find_key_index(key: const u8[:]) -> i64 {
    var cur = 0;
    var start = 0;
    for i in KEYS_BLOB.len {
        if KEYS_BLOB[i] == '\n' {
            if KEYS_BLOB[start..i] == key { return cur; }
            cur++;
            start = i + 1;
        }
    }
    if KEYS_BLOB[start..KEYS_BLOB.len] == key { return cur; }
    return -1;
}

fn msg(locale: i64, key: const u8[:]) -> const u8[:] {
    let idx = find_key_index(key);
    if idx < 0 { return key; }
    return if locale == LOCALE_EN_US { nth_line(EN_BLOB, idx) } else { nth_line(ZH_BLOB, idx) };
}
