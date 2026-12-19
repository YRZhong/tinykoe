import Testing
@testable import TinyKoeKit

/// Input and expected output. Every case must also be idempotent.
let spacingCases: [(String, String)] = [
    // basic
    ("在GitHub上开了PR", "在 GitHub 上开了 PR"),
    ("我用Swift写了一个macOS应用", "我用 Swift 写了一个 macOS 应用"),
    ("等CI跑完再合并", "等 CI 跑完再合并"),
    ("第3章", "第 3 章"),
    ("iPhone16发布了", "iPhone16 发布了"),
    ("5G网络", "5G 网络"),
    ("3.5版本", "3.5 版本"),
    ("2026年12月19日", "2026 年 12 月 19 日"),
    // already spaced: no doubles, idempotent
    ("在 GitHub 上", "在 GitHub 上"),
    ("在 GitHub上", "在 GitHub 上"),
    ("在GitHub 上", "在 GitHub 上"),
    ("Sparkle有没有拿到新的 appcast。", "Sparkle 有没有拿到新的 appcast。"),
    ("中  English  中", "中  English  中"),
    ("中\tA", "中\tA"),
    ("中\nA", "中\nA"),
    ("中\u{3000}A", "中\u{3000}A"),
    ("中\u{00A0}A", "中\u{00A0}A"),
    // punctuation never padded
    ("你好，GitHub。", "你好，GitHub。"),
    ("“Hello”世界", "“Hello”世界"),
    ("（macOS）版本", "（macOS）版本"),
    ("(macOS)版本", "(macOS)版本"),
    ("用`git`命令", "用`git`命令"),
    ("见《Swift编程》", "见《Swift 编程》"),
    ("「Hello」です", "「Hello」です"),
    ("中文、English、日本語", "中文、English、日本語"),
    ("中文...English", "中文...English"),
    ("Wi-Fi连接", "Wi-Fi 连接"),
    ("中-English", "中-English"),
    ("don't了", "don't 了"),
    ("我的email是a@b.com吗", "我的 email 是 a@b.com 吗"),
    ("访问https://tiny.koe.li看看", "访问 https://tiny.koe.li 看看"),
    ("路径/usr/local下", "路径/usr/local 下"),
    // token suffixes
    ("C++语言", "C++ 语言"),
    ("C#开发", "C# 开发"),
    ("增长了15%的用户", "增长了 15% 的用户"),
    ("#话题#很好", "#话题#很好"),
    ("+86的号码", "+86 的号码"),
    ("1+1等于2", "1+1 等于 2"),
    ("$100块", "$100 块"),
    ("花了$100", "花了$100"),
    ("25°C的天气", "25°C 的天气"),
    // other scripts
    ("これはTestです", "これは Test です"),
    ("カタカナABC", "カタカナ ABC"),
    ("コーヒーCoffee", "コーヒー Coffee"),
    ("中・A", "中・A"),
    ("한국어English", "한국어English"),
    ("Café很好", "Café 很好"),
    ("Cafe\u{301}很好", "Cafe\u{301} 很好"),
    ("Ελληνικά希腊", "Ελληνικά 希腊"),
    ("Москва莫斯科", "Москва 莫斯科"),
    ("ＡＢＣ中文１２３", "ＡＢＣ中文１２３"),
    ("3×4等于12", "3×4 等于 12"),
    ("𠀀A", "𠀀 A"),
    ("々A", "々 A"),
    ("中\u{FE0F}A", "中\u{FE0F} A"),
    ("😀中文A😀", "😀中文 A😀"),
    // trivial
    ("", ""), ("中", "中"), ("A", "A"), ("Hello world", "Hello world"), ("纯中文没有英文。", "纯中文没有英文。"),
]

@Suite struct CJKSpacingTests {
    @Test(arguments: spacingCases)
    func spacing(input: String, expected: String) {
        let once = CJKSpacing.apply(input)
        #expect(once == expected)
        #expect(CJKSpacing.apply(once) == once, "not idempotent")
    }
}
