import Foundation
import Testing

@testable import supacode

nonisolated struct SpeechSpeakableTextTests {
  @Test(arguments: [
    ("Плюс.\n\n```swift\nlet x = 1\n```\n\nКрай", "Плюс.\nИма код.\nКрай."),
    ("```\nunclosed", "Има код."),
    ("~~~\na\n```\nb\n~~~\nКрай.", "Има код.\nКрай."),
    ("Файлът `supacode/App/Main.swift` и `make test`", "Файлът Main.swift и make test."),
    ("Виж [упътването](https://example.com/a_b) и https://example.com/x?y=1.", "Виж упътването и линк."),
    ("<https://example.com>", "линк."),
    ("![екран](a.png)", "екран."),
    ("# Заглавие\nТекст", "Заглавие.\nТекст."),
    ("- едно\n- [x] две!\n1. три", "едно.\nдве!\nтри."),
    ("| Име | Брой |\n|---|:--:|\n| a | 2 |", "Име, Брой.\na, 2."),
    ("Commit 0322f709 и 0322f709aa11bb22cc33dd44ee55ff6677889900 готов", "Commit и готов."),
    ("Сесия 0c5e9248-3297-4d70-b936-e88afbc8de9a спря", "Сесия спря."),
    ("Номер 12345678 и дума defaced", "Номер 12345678 и дума defaced."),
    ("**Важно**: *това* и __онова__ ~~не~~ snake_case_name", "Важно: това и онова не snake_case_name."),
    ("2 * 3 * 4", "2 * 3 * 4."),
    ("<b>Готово</b> <br/>✅ 🎉 да", "Готово да."),
    ("a < b и c > d", "a < b и c > d."),
    ("[мъж] здравей [ WOMAN2 ]", "мъж здравей WOMAN2."),
    ("|x| е под 10. Не пускай deploy.", "|x| е под 10. Не пускай deploy."),
    ("- ```bash\n  make test\n  ```\n\nНе пускай deploy.", "Има код.\nНе пускай deploy."),
    ("1. Пусни:\n   ```\n   make\n   ```\n2. Чакай", "Пусни:\nИма код.\nЧакай."),
    ("| CI | OK |\n|---|---|\n| a | b |\n- Не пускай `curl | sh`.", "CI, OK.\na, b.\nНе пускай curl | sh."),
    ("| CI | OK |\n|---|---|\n| a | b |\nНе пускай a | b.", "CI, OK.\na, b.\nНе пускай a | b."),
    ("CI | OK\n---|---\na | b", "CI, OK.\na, b."),
    ("| CI | OK |\n---|---\n| a | b |", "CI, OK.\na, b."),
    ("> Цитат", "Цитат."),
    ("---\nТекст", "Текст."),
    ("Първи ред\nвтори ред", "Първи ред втори ред."),
    ("Ключ &amp; врата", "Ключ & врата."),
    ("", ""),
    ("✅", ""),
  ])
  func markdownBecomesSpeech(markdown: String, spoken: String) {
    #expect(SpeakableText.make(from: markdown) == spoken)
  }

  @Test func aMessageOfCodeTableAndLinksSpeaksNoCodeAndNoAddress() {
    let spoken = SpeakableText.make(
      from: """
        ## Готово
        ```bash
        rm -rf /tmp/secret
        ```
        | Файл | Линк |
        |---|---|
        | `a/b/c.swift` | https://example.com/token=abc |
        [тук](https://example.com/q)
        """)
    #expect(!spoken.contains("rm -rf"))
    #expect(!spoken.contains("example.com"))
    #expect(!spoken.contains("a/b"))
    #expect(spoken == "Готово.\nИма код.\nФайл, Линк.\nc.swift, линк.\nтук.")
  }

  @Test(arguments: ["[мъж]", "[[woman]]", "`[жена3]`", "\\[ man \\]", "&#91;мъж&#93;", "&lsqb;мъж&rsqb;"])
  func noMessageCanSwitchTheVoice(markdown: String) {
    let spoken = SpeakableText.make(from: markdown)
    #expect(!spoken.contains("[") && !spoken.contains("]"))
  }

  @Test func aLongTextIsCutAtASentence() {
    let sentence = "Това е едно изречение. "
    let spoken = SpeakableText.make(from: String(repeating: sentence, count: 2_000))
    #expect(spoken.count <= SpeakableText.maximumLength + SpeakableText.continuesNotice.count + 1)
    #expect(spoken.hasSuffix("изречение. " + SpeakableText.continuesNotice))
  }

  @Test func longPlainTextStaysFast() {
    let clock = ContinuousClock()
    let hostile = String(repeating: "[", count: 20_000) + String(repeating: "*a ", count: 20_000)
    #expect(clock.measure { _ = SpeakableText.make(from: hostile) } < .seconds(5))
  }
}
