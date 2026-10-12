import Foundation
import Testing
@testable import KatusCore

@Suite struct TelegramFormattingTests {
    @Test func markdownBecomesTelegramFormattingAndLiteralHTMLIsEscaped() throws {
        let result = try #require(TelegramFormatting.chunks("""
        # Título

        **Negrito _itálico_** e ~~riscado~~. <b>literal</b> & fim.

        - [x] feito
        - próximo

        [Site](https://example.com?a=1&b=2)
        """).first)
        #expect(result.html == "<b>Título</b>\n\n<b>Negrito <i>itálico</i></b> e <s>riscado</s>. &lt;b&gt;literal&lt;/b&gt; &amp; fim.\n\n☑ feito\n• próximo\n\n<a href=\"https://example.com?a=1&amp;b=2\">Site</a>")
        try validate(result)
    }

    @Test func codeIsLiteralAndCannotBeNestedInsideOtherEntities() throws {
        let result = TelegramFormatting.chunks("""
        **antes `x < 2 && y > 3` depois**

        ```swift
        let value = "**literal** & <tag>"
        ```
        """)
        #expect(result.first?.html?.contains("<b>antes </b><code>x &lt; 2 &amp;&amp; y &gt; 3</code><b> depois</b>") == true)
        #expect(result.first?.html?.contains("<pre><code class=\"language-swift\">let value = &quot;**literal** &amp; &lt;tag&gt;&quot;</code></pre>") == true)
        for part in result { try validate(part) }
    }

    @Test func tablesQuotesAndNestedListsRemainReadable() throws {
        let result = try #require(TelegramFormatting.chunks("""
        > **Citação**

        1. primeiro
           - detalhe
        2. segundo

        | Nome | Valor |
        | --- | --- |
        | **A** | `10` |
        """).first)
        #expect(result.html?.contains("<blockquote><b>Citação</b></blockquote>") == true)
        #expect(result.text.contains("1. primeiro\n  • detalhe\n2. segundo"))
        #expect(result.html?.contains("<pre>Nome | Valor\n─────┼──────\nA    | 10</pre>") == true)
        try validate(result)
    }

    @Test func unicodeAndCodeStayIntactAcrossBalancedChunks() throws {
        let code = String(repeating: "if 😀 < 2 && ok { print(\"👨‍👩‍👧‍👦\") }\n", count: 350)
        let result = TelegramFormatting.chunks("```swift\n\(code)```", limit: 333)
        #expect(result.count > 20)
        #expect(result.map(\.text).joined() == String(code.dropLast()))
        for part in result {
            #expect(part.html?.hasPrefix("<pre><code class=\"language-swift\">") == true)
            #expect(part.html?.hasSuffix("</code></pre>") == true)
            #expect(part.text.utf16.count <= 333)
            #expect(!part.text.hasPrefix("\u{200d}") && !part.text.hasSuffix("\u{200d}"))
            try validate(part)
        }
    }

    @Test func longLinksAndNestedEmphasisReopenInEachChunk() throws {
        let label = String(repeating: "á & 😀 ", count: 900) + "fim"
        let result = TelegramFormatting.chunks("[**\(label)**](https://example.com)")
        #expect(result.count > 1)
        #expect(result.map(\.text).joined() == label)
        for part in result {
            #expect(part.html?.hasPrefix("<a href=\"https://example.com\"><b>") == true)
            #expect(part.html?.hasSuffix("</b></a>") == true)
            try validate(part)
        }
    }

    @Test func unsupportedLinksAndMalformedMarkdownNeverCreateArbitraryHTML() throws {
        let input = "\\*literal\\* &amp; &#38;lt; [file](/tmp/a.swift) [bad](javascript:alert) **unclosed\n\n<script>alert('x')</script>"
        let result = try #require(TelegramFormatting.chunks(input).first)
        #expect(result.text.contains("*literal* & &lt; file (/tmp/a.swift) bad (javascript:alert) **unclosed"))
        #expect(result.html?.contains("<script>") == false)
        #expect(result.html?.contains("href=") == false)
        try validate(result)
        #expect(TelegramFormatting.chunks(" \n\t").isEmpty)
        let unclosedCode = try #require(TelegramFormatting.chunks("```\n<xml> & **literal**").first)
        #expect(unclosedCode.html == "<pre>&lt;xml&gt; &amp; **literal**</pre>")
        try validate(unclosedCode)
    }

    @Test func formattedChunksAndCaptionsSurviveRestartWithoutReparsing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "telegram-format-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "test.sqlite"), store = try Store(path: path)
        var settings = TelegramSettings(); settings.botID = 123; settings.accountID = 456
        let channel = try store.telegramChannel(settings)
        let code = String(repeating: "<script> **literal** 😀\n", count: 400)
        try store.insert(Event(jobID: channel.jobID, kind: .reply, text: "```js\n\(code)```"))
        try store.relayTelegramEvents(123, render: TelegramService.render)
        try store.enqueueTelegramFile(folder.appending(path: "image.png"), caption: "**\(String(repeating: "a", count: 1024))**", botID: 123)
        #expect(throws: KatusError.self) {
            try store.enqueueTelegramFile(folder.appending(path: "image.png"), caption: String(repeating: "a", count: 1025), botID: 123)
        }
        let restarted = try Store(path: path)
        try restarted.relayTelegramEvents(123, render: TelegramService.render)
        var text = "", captions = 0
        while let output = try restarted.nextTelegramOutput(123) {
            try validate(.init(text: output.text, html: output.html))
            if output.file != nil {
                captions += 1
                #expect(output.text.count == 1024)
                #expect(output.html == "<b>\(output.text)</b>")
            } else {
                text += output.text
                #expect(output.html?.hasPrefix("<pre><code class=\"language-js\">") == true)
            }
            try restarted.sentTelegram(output)
        }
        #expect(text == String(code.dropLast()))
        #expect(captions == 1)
    }

    @Test func installCarriesTheScriptAndItsLicenseWithTheExecutable() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "telegram-resources-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try RuntimeResources.install(beside: folder.appending(path: "katus"))
        // Also exercise replacement on upgrades.
        try RuntimeResources.install(beside: folder.appending(path: "katus"))
        let enumerator = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        let names = enumerator.compactMap { ($0 as? URL)?.lastPathComponent }
        #expect(names.contains("telegram-format.js"))
        #expect(names.contains("marked.js"))
        #expect(names.contains("MARKED-LICENSE.txt"))
    }

    private func validate(_ result: TelegramFormattedText) throws {
        let html = try #require(result.html)
        let parser = XMLParser(data: Data("<root>\(html)</root>".utf8))
        let validator = TelegramHTMLValidator()
        parser.delegate = validator
        #expect(parser.parse())
        #expect(validator.text == result.text)
        #expect(validator.stack.isEmpty)
    }
}

private final class TelegramHTMLValidator: NSObject, XMLParserDelegate {
    var stack: [String] = []
    var text = ""
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        #expect(["root", "b", "i", "s", "a", "code", "pre", "blockquote"].contains(name))
        if name == "code" { #expect(stack == ["root"] || stack == ["root", "pre"]) }
        if name == "pre" { #expect(stack == ["root"]) }
        if name == "a" || name == "blockquote" { #expect(!stack.contains(name)) }
        stack.append(name)
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        #expect(stack.popLast() == name)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
}
