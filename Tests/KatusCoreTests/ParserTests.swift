import Foundation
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

    @Test func finishedToolsAreReported() throws {
        var claude = ClaudeParser()
        let result = #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"ok"}]}}"#
        #expect(try claude.parse(result) == [.toolDone])
        var codex = CodexTranslator(turnID: "t1", cwd: "/repo")
        let done = #"{"method":"item/completed","params":{"item":{"type":"commandExecution","id":"exec-1","command":"go test","status":"completed"}}}"#
        #expect(try codex.translate(try #require(JSONValue.parse(done))) == [.toolDone])
    }

    @Test func claudeWithoutResultFails() {
        var p = ClaudeParser()
        #expect(throws: AgentError.self) { _ = try p.finish() }
    }

    /// Messages recorded from `codex app-server` 0.161.0, trimmed.
    @Test func codexAppServerTurn() throws {
        var t = CodexTranslator(turnID: "t1", cwd: "/repo")
        let lines = [
            #"{"method":"thread/tokenUsage/updated","params":{"threadId":"th","turnId":"t0","tokenUsage":{"total":{"inputTokens":1000,"outputTokens":10}}}}"#,
            #"{"method":"item/started","params":{"item":{"type":"commandExecution","id":"exec-1","command":"/bin/zsh -lc \"go test ./...\"","status":"inProgress"},"threadId":"th","turnId":"t1"}}"#,
            #"{"method":"item/started","params":{"item":{"type":"fileChange","id":"exec-2","changes":[{"path":"/repo/api/list.go","kind":{"type":"update","move_path":null},"diff":""}],"status":"inProgress"}}}"#,
            #"{"method":"item/completed","params":{"item":{"type":"fileChange","id":"exec-2","changes":[{"path":"/repo/api/list.go","kind":{"type":"update","move_path":null},"diff":""}],"status":"completed"}}}"#,
            #"{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"Vou rodar os testes.","phase":"commentary"}}}"#,
            #"{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m2","text":"","phase":"final_answer"}}}"#,
            #"{"method":"item/agentMessage/delta","params":{"itemId":"m2","delta":"Pronto"}}"#,
            #"{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m2","text":"Pronto","phase":"final_answer"}}}"#,
            #"{"method":"thread/tokenUsage/updated","params":{"threadId":"th","turnId":"t1","tokenUsage":{"total":{"inputTokens":1500,"outputTokens":40}}}}"#,
            #"{"method":"turn/completed","params":{"threadId":"th","turn":{"id":"t1","items":[],"status":"completed","error":null}}}"#,
        ]
        var events: [AgentEvent] = []
        for line in lines { events += try t.translate(try #require(JSONValue.parse(line))) }
        #expect(events == [
            .tool(name: "shell", detail: "go test ./..."), .tool(name: "edit", detail: "api/list.go"), .toolDone,
            .text("Vou rodar os testes."), .text("\n\nPronto"),
            .usage(input: 500, output: 30, costUSD: nil), .done(reply: "Pronto", structured: nil),
        ])
        #expect(t.finished)
    }

    @Test func codexFailedTurnThrowsTheBackendMessage() throws {
        var t = CodexTranslator(turnID: "t1", cwd: "/repo")
        let failed = #"{"method":"turn/completed","params":{"turn":{"id":"t1","status":"failed","error":{"message":"{\"type\":\"error\",\"status\":400,\"error\":{\"message\":\"model not supported\"}}","codexErrorInfo":"other"}}}}"#
        #expect(throws: AgentError.self) { _ = try t.translate(try #require(JSONValue.parse(failed))) }
        let limit: JSONValue = .object(["message": .string("You've hit your usage limit"), "codexErrorInfo": .string("usageLimitExceeded")])
        #expect(CodexTranslator.isRateLimit(limit))
        #expect(CodexTranslator.message(JSONValue.parse(#"{"message":"{\"error\":{\"message\":\"model not supported\"}}"}"#)) == "model not supported")
    }

    @Test func codexCommandsLoseTheirShellWrapper() {
        #expect(CodexTranslator.command(#"/bin/zsh -lc "printf '%s\\n' \"hi\" > a.txt""#) == #"printf '%s\n' "hi" > a.txt"#)
        #expect(CodexTranslator.command("/bin/zsh -lc ls") == "ls")
        #expect(CodexTranslator.command("git status") == "git status")
    }

    @Test func codexRequestsBecomeToolCalls() throws {
        var t = CodexTranslator(turnID: "t1", cwd: "/repo")
        _ = try t.translate(try #require(JSONValue.parse(
            #"{"method":"item/started","params":{"item":{"type":"fileChange","id":"exec-9","changes":[{"path":"/repo/hello.txt","kind":{"type":"add"},"diff":""}],"status":"inProgress"}}}"#)))
        let command = try #require(JSONValue.parse(#"{"command":"/bin/zsh -lc \"npm install\"","itemId":"exec-8"}"#))
        let shell = try #require(t.toolCall("item/commandExecution/requestApproval", command))
        #expect(shell.tool == "shell" && shell.detail == "npm install" && shell.input["command"]?.string == "npm install")
        let editParams = try #require(JSONValue.parse(#"{"itemId":"exec-9"}"#))
        let edit = try #require(t.toolCall("item/fileChange/requestApproval", editParams))
        #expect(edit.detail == "hello.txt" && edit.input["paths"]?.array?.first?.string == "/repo/hello.txt")
        #expect(t.toolCall("item/tool/call", .object([:])) == nil)
        #expect(CodexTranslator.reply(to: "item/commandExecution/requestApproval", params: command, allow: false)["decision"]?.string == "decline")
    }

    @Test func codexQuestionsAreAnsweredByID() throws {
        let params = try #require(JSONValue.parse(#"{"questions":[{"id":"q1","header":"Env","question":"Which environment?","options":[{"label":"staging","description":""}]}]}"#))
        #expect(CodexTranslator.questions(params).first?.options.first?.label == "staging")
        let reply = CodexTranslator.reply(toQuestions: params, answers: ["Which environment?": "staging"])
        #expect(reply["answers"]?["q1"]?["answers"]?.array?.first?.string == "staging")
    }

    @Test func claudeDropsPermissionFlagsFromOlderConfigs() {
        #expect(ClaudeAgent.withoutPermissionFlags(["--permission-mode", "acceptEdits", "--model", "opus", "--dangerously-skip-permissions"])
            == ["--model", "opus"])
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

    @Test func theJobsEffortReachesEachAgent() {
        let claude = ClaudeAgent(binary: "/bin/claude", extraArguments: [])
        let args = claude.arguments(for: AgentRequest(prompt: "oi", cwd: URL(fileURLWithPath: "/tmp"), effort: .xhigh))
        #expect(args.firstIndex(of: "--effort").map { args[$0 + 1] } == "xhigh")
        #expect(!claude.arguments(for: AgentRequest(prompt: "oi", cwd: URL(fileURLWithPath: "/tmp"))).contains("--effort"))
        // Codex's models go up to xhigh.
        #expect(ReasoningEffort.max.codex == "xhigh" && ReasoningEffort.low.codex == "low")
        #expect(Destination.codex.takesEffort && Destination.conductor.takesEffort && !Destination.heavy.takesEffort)
    }

    @Test func rateLimitDetection() {
        #expect(AgentError.looksLikeRateLimit("You've hit your usage limit"))
        #expect(AgentError.looksLikeRateLimit("HTTP 429 Too Many Requests"))
        #expect(!AgentError.looksLikeRateLimit("file not found"))
    }

    /// What Claude Code 2.1.296 sends while it compacts its context on its own.
    @Test func claudeCompactingIsAStep() throws {
        var p = ClaudeParser()
        let lines = [
            #"{"type":"system","subtype":"status","status":"compacting","session_id":"s1"}"#,
            #"{"type":"system","subtype":"status","status":null,"session_id":"s1"}"#,
            #"{"type":"system","subtype":"init","session_id":"s1"}"#,
            #"{"type":"system","subtype":"compact_boundary","session_id":"s1","compact_metadata":{"trigger":"auto","pre_tokens":180000}}"#,
            #"{"type":"user","isReplay":false,"isSynthetic":true,"message":{"role":"user","content":"This session is being continued"}}"#,
        ]
        var events: [AgentEvent] = []
        for line in lines { events += try p.parse(line) }
        #expect(events == [.tool(name: AgentEvent.compaction, detail: ""), .toolDone, .session("s1")])
        // A boundary with no status before it still shows the step.
        #expect(try p.parse(lines[3]) == [.tool(name: AgentEvent.compaction, detail: ""), .toolDone])
    }

    @Test func codexCompactionIsAStep() throws {
        var t = CodexTranslator(turnID: "t1", cwd: "/repo")
        let started = #"{"method":"item/started","params":{"item":{"type":"contextCompaction","id":"c1"},"threadId":"th","turnId":"t1"}}"#
        let completed = #"{"method":"item/completed","params":{"item":{"type":"contextCompaction","id":"c1"},"threadId":"th","turnId":"t1"}}"#
        #expect(try t.translate(try #require(JSONValue.parse(started))) == [.tool(name: AgentEvent.compaction, detail: "")])
        #expect(try t.translate(try #require(JSONValue.parse(completed))) == [.toolDone])
    }

    @Test func agyStepsEndAndCheckpointsAreCompactions() throws {
        var p = AgyParser()
        let active = #"{"event":"step_update","step_update":{"step_index":4,"state":"ACTIVE","step_type":"checkpoint"}}"#
        let done = #"{"event":"step_update","step_update":{"step_index":4,"state":"DONE","step_type":"checkpoint"}}"#
        #expect(try p.parse(active) == [.tool(name: AgentEvent.compaction, detail: "")])
        #expect(try p.parse(done) == [.toolDone])
        #expect(try p.parse(done).isEmpty)
        // Recorded from agy 1.3.3: a tool step names the tool and its parameters.
        let shell = #"{"event":"step_update","step_update":{"step_index":5,"state":"ACTIVE","step_type":"tool","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"ls -la"}}}}"#
        #expect(try p.parse(shell) == [.tool(name: "shell", detail: "ls -la")])
        let read = #"{"event":"step_update","step_update":{"step_index":6,"state":"DONE","step_type":"tool","tool_name":"view_file","tool_info":{"name":"view_file","parameters":{"AbsolutePath":"/repo/nota.txt"},"output":"2 lines"}}}"#
        #expect(try p.parse(read) == [.tool(name: "read", detail: "/repo/nota.txt"), .toolDone])
        let unknown = #"{"event":"step_update","step_update":{"step_index":7,"state":"ACTIVE","step_type":"tool","tool_name":"browser_click","tool_info":{"parameters":{"Index":3}}}}"#
        #expect(try p.parse(unknown).first == .tool(name: "browser_click", detail: summarize(JSONValue.parse(#"{"Index":3}"#))))
        let mcp = #"{"event":"step_update","step_update":{"step_index":9,"state":"ACTIVE","step_type":"tool","tool_name":"call_mcp_tool","tool_info":{"parameters":{"ToolName":"job_context","ServerName":"katus","Arguments":{}}}}}"#
        #expect(try p.parse(mcp).first == .tool(name: "katus.job_context", detail: summarize(.object([:]))))
        // Steps that are the agent's own planning are not tools.
        #expect(try p.parse(#"{"event":"step_update","step_update":{"step_index":8,"state":"DONE","step_type":"planner_response"}}"#).isEmpty)
    }

    @Test func contextOverflowDetection() throws {
        #expect(AgentError(message: "Prompt is too long").contextOverflow)
        #expect(!AgentError(message: "file not found").contextOverflow)
        #expect(!AgentError(message: "Prompt is too long", contextOverflow: false).contextOverflow)

        var claude = ClaudeParser()
        do {
            _ = try claude.parse(#"{"type":"result","subtype":"success","is_error":true,"result":"Prompt is too long"}"#)
            Issue.record("an error result should throw")
        } catch let error as AgentError {
            #expect(error.contextOverflow)
        }

        var codex = CodexTranslator(turnID: "t1", cwd: "/repo")
        let failed = #"{"method":"turn/completed","params":{"turn":{"id":"t1","status":"failed","error":{"message":"too big","codexErrorInfo":"contextWindowExceeded"}}}}"#
        do {
            _ = try codex.translate(try #require(JSONValue.parse(failed)))
            Issue.record("a failed turn should throw")
        } catch let error as AgentError {
            #expect(error.contextOverflow && !error.rateLimited)
        }
    }
}
