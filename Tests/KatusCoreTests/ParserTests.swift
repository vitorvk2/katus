import Testing
@testable import KatusCore

/// Lines captured from the real CLIs (trimmed).
@Suite struct ParserTests {
    @Test func claudeStream() throws {
        var p = ClaudeParser()
        var events: [AgentEvent] = []
        let lines = [
            #"{"type":"system","subtype":"init","session_id":"9c04","tools":[]}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"o"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"k"}}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"ok"},{"type":"tool_use","name":"Bash","input":{"command":"ls"}}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"9c04","total_cost_usd":0.003,"usage":{"input_tokens":2,"cache_read_input_tokens":10,"cache_creation_input_tokens":5,"output_tokens":4}}"#,
        ]
        for line in lines { events += try p.parse(line) }
        events += try p.finish()
        #expect(events == [
            .session("9c04"), .text("o"), .text("k"), .tool(name: "Bash", detail: "ls"),
            .usage(input: 17, output: 4, costUSD: 0.003), .done(reply: "ok", structured: nil),
        ])
    }

    @Test func claudeStructuredOutput() throws {
        var p = ClaudeParser()
        let events = try p.parse(#"{"type":"result","is_error":false,"result":"{}","structured_output":{"action":"execute"},"usage":{}}"#)
        guard case .done(_, let structured) = events.last else { Issue.record("no done event"); return }
        #expect(structured?["action"]?.string == "execute")
    }

    @Test func claudeErrorIsThrown() {
        var p = ClaudeParser()
        #expect(throws: AgentError.self) {
            _ = try p.parse(#"{"type":"result","is_error":true,"result":"Claude usage limit reached","api_error_status":429}"#)
        }
    }

    @Test func claudeWithoutResultFails() {
        var p = ClaudeParser()
        #expect(throws: AgentError.self) { _ = try p.finish() }
    }

    @Test func codexStream() throws {
        var p = CodexParser()
        var events: [AgentEvent] = []
        let lines = [
            "Reading additional input from stdin...",
            #"{"type":"thread.started","thread_id":"01a1"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"go test ./..."}}"#,
            #"{"type":"item.completed","item":{"id":"item_2","type":"file_change","changes":[{"path":"api/list.go","kind":"update"}]}}"#,
            #"{"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":"ok"}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":17130,"cached_input_tokens":11008,"output_tokens":5}}"#,
        ]
        for line in lines { events += try p.parse(line) }
        events += try p.finish()
        #expect(events == [
            .session("01a1"), .tool(name: "shell", detail: "go test ./..."), .tool(name: "edit", detail: "api/list.go"),
            .text("ok"), .usage(input: 17130, output: 5, costUSD: nil), .done(reply: "ok", structured: nil),
        ])
    }

    @Test func codexFailedTurnThrows() {
        var p = CodexParser()
        #expect(throws: AgentError.self) {
            _ = try p.parse(#"{"type":"turn.failed","error":{"message":"boom"}}"#)
        }
    }

    @Test func agyStream() throws {
        var p = AgyParser()
        var events: [AgentEvent] = []
        let lines = [
            #"{"event":"init","conversation_id":"1b69","init":{"model":"gemini-3.8-flash-low"}}"#,
            #"{"event":"step_update","step_update":{"step_index":0,"state":"DONE","step_type":"user_input"}}"#,
            #"{"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"ok"}}"#,
            #"{"event":"result","result":{"conversation_id":"1b69","status":"SUCCESS","response":"ok\n","usage":{"input_tokens":24856,"output_tokens":1}}}"#,
        ]
        for line in lines { events += try p.parse(line) }
        events += try p.finish()
        #expect(events == [
            .session("1b69"), .text("ok"), .usage(input: 24856, output: 1, costUSD: nil), .done(reply: "ok", structured: nil),
        ])
    }

    @Test func rateLimitDetection() {
        #expect(AgentError.looksLikeRateLimit("You've hit your usage limit"))
        #expect(AgentError.looksLikeRateLimit("HTTP 429 Too Many Requests"))
        #expect(!AgentError.looksLikeRateLimit("file not found"))
    }
}
