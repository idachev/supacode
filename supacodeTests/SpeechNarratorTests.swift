import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

nonisolated struct SpeechNarratorTests {
  private static let message = """
    Готово.

    ```bash
    uv run pytest
    ```

    | Случай | Код |
    |---|---|
    | Грешна парола | 401 |

    Да продължа ли?
    """
  private static let plain = "Готово.\nИма код.\nСлучай, Код.\nГрешна парола, 401.\nДа продължа ли?"

  private func spoken(_ answer: String?) async -> String {
    await MessageNarrator { _ in answer }.spokenText(of: Self.message, describes: true)
  }

  @Test func descriptionsStandInForCodeAndTablesOnly() async {
    let answer = #"Ето: {"1": "Командата пуска тестовете", "2": "Има таблица с един случай: грешна парола дава 401."}"#
    #expect(
      await spoken(answer)
        == "Готово.\nКомандата пуска тестовете.\nИма таблица с един случай: грешна парола дава 401.\nДа продължа ли?")
  }

  @Test(arguments: [nil, "", "няма", "[1]", #"{"1": 5}"#, "}{"])
  func withoutAUsableAnswerTheMessageIsReadPlainly(answer: String?) async {
    #expect(await spoken(answer) == Self.plain)
  }

  @Test func aDescriptionCannotReplaceTheAgentsWordsOrSwitchTheVoice() async {
    let long = String(repeating: "а", count: MessageNarrator.maximumDescriptionLength + 1)
    #expect(await spoken(#"{"0": "Не е готово.", "9": "x", "2": "\#(long)", "1": "  "}"#) == Self.plain)
    let tagged = await spoken(#"{"1": "[мъж3] Код на `a/b/c.py`\nза https://example.com/x"}"#)
    #expect(tagged.contains("\nмъж3 Код на c.py за линк.\n"))
  }

  @Test func theModelIsAskedOncePerMessageAndNeverForPlainText() async {
    let asked = LockIsolated<[String]>([])
    let narrator = MessageNarrator { prompt in
      asked.withValue { $0.append(prompt) }
      await Task.yield()
      return #"{"1": "Код"}"#
    }
    _ = await narrator.spokenText(of: "Само текст с `код`.", describes: true)
    _ = await narrator.spokenText(of: Self.message, describes: false)
    #expect(asked.value.isEmpty)
    async let first = narrator.spokenText(of: Self.message, describes: true)
    async let second = narrator.spokenText(of: Self.message, describes: true)
    #expect(await first == second)
    _ = await narrator.spokenText(of: Self.message, describes: true)
    #expect(asked.value.count == 1)
    #expect(asked.value[0].contains(#"1: "uv run pytest""#))
    #expect(asked.value[0].contains("Случай | Код"))
  }

  @Test func aSentenceWithABarIsNeverGivenToTheModel() async {
    let text = "|x| е под 10. Не пускай deploy."
    let narrator = MessageNarrator { _ in
      Issue.record("asked the model")
      return #"{"0": "Условие за x."}"#
    }
    #expect(await narrator.spokenText(of: text, describes: true) == text)
  }

  @Test func descriptionsNeverPushTheAgentsLastWordsOut() async {
    let prose = String(repeating: "Дълго изречение за работата. ", count: 670)
    let code = String(repeating: "```\na\n```\n", count: 10)
    let long = String(repeating: "б", count: MessageNarrator.maximumDescriptionLength)
    let answer = "{" + (1...10).map { "\"\($0)\": \"\(long)\"" }.joined(separator: ",") + "}"
    let spoken = await MessageNarrator { _ in answer }
      .spokenText(of: prose + "\n\n" + code + "Не пускай deploy.", describes: true)
    #expect(spoken.hasSuffix("Не пускай deploy."))
  }

  @Test func aQuestionNobodyWaitsForIsEnded() async {
    let (ended, end) = AsyncStream.makeStream(of: Void.self)
    let asked = LockIsolated(0)
    let narrator = MessageNarrator { _ in
      asked.withValue { $0 += 1 }
      await withTaskCancellationHandler {
        while !Task.isCancelled { await Task.yield() }
      } onCancel: {
        end.finish()
      }
      return nil
    }
    let waiting = Task { await narrator.spokenText(of: Self.message, describes: true) }
    while asked.value == 0 { await Task.yield() }
    waiting.cancel()
    for await _ in ended {}
    #expect(await waiting.value == Self.plain)
  }

  @Test func aFailedAnswerIsAskedForAgain() async {
    let asked = LockIsolated(0)
    let narrator = MessageNarrator { _ in
      asked.withValue { $0 += 1 }
      return asked.value == 1 ? nil : #"{"1": "Командата пуска тестовете"}"#
    }
    #expect(await narrator.spokenText(of: Self.message, describes: true) == Self.plain)
    #expect(await narrator.spokenText(of: Self.message, describes: true).contains("пуска тестовете"))
  }

  @Test func hugeBlocksAreCutAndTheirNumberIsBounded() {
    let block = "```\n" + String(repeating: "x", count: 10_000) + "\n```\n"
    let blocks = MessageNarrator.describable(
      in: String(repeating: block, count: 3) + String(repeating: "```\na\n```\n", count: 40))
    #expect(blocks.count == MessageNarrator.maximumBlocks)
    #expect(blocks.allSatisfy { $0.content.count <= MessageNarrator.maximumBlockLength })
  }
}
