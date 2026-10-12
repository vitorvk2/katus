import Foundation

/// One bot, one owner and one durable Katus conversation. Polling, execution and delivery
/// run independently so a slow agent or Telegram outage cannot discard the next message.
public actor TelegramService {
    let settings: TelegramSettings
    let engine: any TelegramEngine
    let transport: any TelegramTransport
    let report: @Sendable (TelegramConnection, String?, String?) async -> Void
    private var nextCompactCheck = Date.distantPast
    private var nextCompactAttempt = Date.distantPast
    let filesRoot: URL
    private var preparingMedia = false
    private var preparation: Task<(text: String, files: [String]), Error>?
    private var processingControls = false
    private var resettingConversation = false

    public init(settings: TelegramSettings, token: String, engine: Engine,
                report: @escaping @Sendable (TelegramConnection, String?, String?) async -> Void = { _, _, _ in }) {
        self.settings = settings
        self.engine = engine
        self.transport = TelegramClient(token: token)
        self.report = report
        self.filesRoot = Paths.jobs
    }

    init(settings: TelegramSettings, engine: any TelegramEngine, transport: any TelegramTransport,
         report: @escaping @Sendable (TelegramConnection, String?, String?) async -> Void = { _, _, _ in },
         filesRoot: URL = Paths.jobs) {
        self.settings = settings
        self.engine = engine
        self.transport = transport
        self.report = report
        self.filesRoot = filesRoot
    }

    public func run() async {
        while !Task.isCancelled {
            do {
                let username = try await transport.validate(botID: settings.botID)
                let channel = try engine.store.telegramChannel(settings)
                try Task.checkCancellation()
                await report(.connected, username, nil)
                Log.info("Telegram @\(username) ready; conversation \(channel.jobID), restricted to its owner")
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await self.poll() }
                    group.addTask { try await self.work() }
                    group.addTask { try await self.deliver() }
                    group.addTask { try await self.showActivity() }
                    try await group.waitForAll()
                }
                return
            } catch {
                if Task.isCancelled { return }
                Log.warn("Telegram: \(error.localizedDescription)")
                await report(.retrying, nil, error.localizedDescription)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func poll() async throws {
        while !Task.isCancelled {
            do {
                // Pending control messages survive a restart too.
                try await processControls()
                let updates = try await transport.updates(offset: engine.store.telegramOffset(settings.botID))
                try Task.checkCancellation()
                try engine.store.receiveTelegram(updates, settings: settings)
                await report(.connected, nil, nil)
            } catch { try await retry(error) }
        }
    }

    /// Refresh the channel for every command: /new changes it without restarting the poller.
    func processControls() async throws {
        guard !processingControls else { return }
        processingControls = true
        defer { processingControls = false }
        while let input = try engine.store.telegramInputs(settings.botID).first(where: { $0.command?.interrupts == true }),
              let command = input.command {
            if command.name == "/new" {
                guard command.argument.isEmpty else {
                    try engine.store.finishTelegram(input, reply: "Use /new para iniciar uma conversa nova.")
                    continue
                }
                resettingConversation = true
                defer { resettingConversation = false }
                // Switch first, so a media download finishing during cancel cannot submit to the old job.
                if let reset = try engine.store.newTelegramConversation(input, settings: settings) {
                    preparation?.cancel()
                    _ = await engine.cancel(reset.previousJobID)
                    for file in reset.files { TelegramFiles.removeStaged(URL(fileURLWithPath: file)) }
                    nextCompactCheck = .distantPast
                    nextCompactAttempt = .distantPast
                }
            } else {
                let jobID = try engine.store.telegramChannel(settings).jobID
                let reply = await control(command, jobID: jobID)
                try engine.store.finishTelegram(input, reply: reply)
            }
            try Task.checkCancellation()
        }
    }

    private func work() async throws {
        while !Task.isCancelled {
            do {
                try await processNext()
                try await Task.sleep(for: .milliseconds(500))
            } catch { try await retry(error) }
        }
    }

    /// A single worker calls this, keeping ordinary messages in receipt order.
    func processNext(now: Date = .now) async throws {
        guard !processingControls else { return }
        let jobID = try engine.store.telegramChannel(settings).jobID
        guard let job = try engine.store.job(jobID), job.deletedAt == nil else { return }
        guard !(await engine.isRunning(jobID)) else { return }
        let inputs = try engine.store.telegramInputs(settings.botID)
        guard !processingControls, try engine.store.telegramChannel(settings).jobID == jobID,
              !inputs.contains(where: { $0.command?.name == "/new" }) else { return }
        let input = inputs.first { !($0.command?.interrupts ?? false) }
        if let input, let command = input.command {
            if command.name == "/compact" {
                do {
                    _ = try await engine.compact(jobID, focus: command.argument.isEmpty ? nil : command.argument)
                    try engine.store.finishTelegram(input, reply: "Conversa compactada. O próximo envio mantém o contexto pelo resumo.")
                } catch {
                    try Task.checkCancellation()
                    try engine.store.finishTelegram(input, reply: "Não foi possível compactar: \(error.localizedDescription)")
                }
            } else {
                try engine.store.finishTelegram(input, reply: "Comando desconhecido. Use /help.")
            }
            return
        }
        if now >= nextCompactAttempt && (input != nil || now >= nextCompactCheck) {
            nextCompactCheck = now.addingTimeInterval(30)
            let events = try engine.store.events(of: jobID)
            if settings.shouldCompact(events, now: now) {
                // Failed compaction must not block messages or retry on every worker tick.
                nextCompactAttempt = now.addingTimeInterval(300)
                do { _ = try await engine.compact(jobID, focus: nil) }
                catch { Log.warn("Telegram automatic compaction: \(error.localizedDescription)") }
            }
        }
        guard let input else { return }
        try Task.checkCancellation()
        guard input.hasMedia || input.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            try engine.store.finishTelegram(input, reply: "Envie texto, foto, documento, vídeo, áudio ou mensagem de voz. Esse tipo de mensagem ainda não é compatível.")
            return
        }
        let batch = TelegramInput.batch(inputs)
        // An album can arrive in several getUpdates responses. Wait for one quiet second.
        if input.albumID != nil, let newest = batch.compactMap(\.receivedAt).max(), now.timeIntervalSince(newest) < 1 { return }
        preparingMedia = batch.contains(where: \.hasMedia)
        let preparation = Task { try await self.prepare(batch, jobID: jobID) }
        self.preparation = preparation
        defer { preparingMedia = false; self.preparation = nil }
        let prepared: (text: String, files: [String])
        do {
            prepared = try await withTaskCancellationHandler {
                try await preparation.value
            } onCancel: {
                preparation.cancel()
            }
        } catch {
            // /new cancels a pending download/transcription without delaying the fresh conversation.
            if !Task.isCancelled, try engine.store.telegramChannel(settings).jobID != jobID { return }
            throw error
        }
        guard !resettingConversation, try engine.store.telegramChannel(settings).jobID == jobID else { return }
        guard !prepared.files.isEmpty || !batch.contains(where: \.hasMedia) else {
            try engine.store.finishTelegram(batch, reply: prepared.text)
            return
        }
        try Task.checkCancellation()
        var submission = Submission(text: prepared.text, jobID: jobID, isNew: false, attachments: prepared.files)
        submission.telegramInputs = batch
        _ = try await engine.submit(submission)
    }

    /// Typing continues while an agent boots or thinks, even when it has not produced text yet.
    private func showActivity() async throws {
        while !Task.isCancelled {
            let jobID = try engine.store.telegramChannel(settings).jobID
            let running = await engine.isRunning(jobID)
            if preparingMedia || running {
                try? await transport.typing(accountID: settings.accountID)
            }
            try await Task.sleep(for: .seconds(4))
        }
    }

    private func deliver() async throws {
        while !Task.isCancelled {
            do {
                let sent = try await deliverNext()
                try await Task.sleep(for: .milliseconds(sent ? 1000 : 500))
            } catch { try await retry(error) }
        }
    }

    /// The durable outbox is acknowledged only after Telegram confirms this chunk.
    func deliverNext() async throws -> Bool {
        guard !resettingConversation else { return false }
        try engine.store.relayTelegramEvents(settings.botID, render: Self.render)
        guard let output = try engine.store.nextTelegramOutput(settings.botID) else { return false }
        if let path = output.file {
            let file = URL(fileURLWithPath: path)
            do { try await transport.send(file: file, caption: output.text, html: output.html, accountID: settings.accountID) }
            catch let error as TelegramMediaError {
                try engine.store.failTelegramOutput(output, reason: "Não consegui enviar \(file.lastPathComponent): \(error.localizedDescription)")
                TelegramFiles.removeStaged(file)
                return true
            } catch let error as TelegramAPIError where [400, 404, 413].contains(error.code) {
                try engine.store.failTelegramOutput(output, reason: "O Telegram recusou o arquivo \(file.lastPathComponent). Tente outro formato ou um arquivo menor.")
                TelegramFiles.removeStaged(file)
                return true
            }
        } else {
            try await transport.send(text: output.text, html: output.html, accountID: settings.accountID)
        }
        try engine.store.sentTelegram(output)
        if let file = output.file { TelegramFiles.removeStaged(URL(fileURLWithPath: file)) }
        return true
    }

    private func retry(_ error: Error) async throws {
        try Task.checkCancellation()
        Log.warn("Telegram: \(error.localizedDescription)")
        await report(.retrying, nil, error.localizedDescription)
        let delay = max(3, (error as? TelegramAPIError)?.retryAfter ?? 5)
        try await Task.sleep(for: .seconds(delay))
    }

    static func render(_ event: Event) -> String? {
        switch event.kind {
        case .reply where event.data?["delegated"]?.bool != true:
            return event.text
        case .error:
            return "Erro no Katus: " + (event.text ?? "falha na execução")
        case .approval:
            guard let approval = Approval(event: event) else { return nil }
            return "Permissão necessária — \(approval.tool)\n\(approval.detail)\n\(approval.reason ?? "")\n\n/approve \(approval.id)\n/deny \(approval.id)"
        case .question:
            guard let question = UserQuestion(event: event) else { return nil }
            let body = question.items.map { item in
                item.question + "\n" + item.options.map { "• " + $0.label }.joined(separator: "\n")
            }.joined(separator: "\n\n")
            let format = question.items.count == 1 ? "sua resposta" : "{\"pergunta\":\"resposta\",…}"
            return "\(body)\n\n/answer \(question.id) \(format)"
        case .status where event.text == JobStatus.cancelled.rawValue:
            return "Execução cancelada."
        case .status where event.text == JobStatus.failed.rawValue:
            return "A execução falhou ou foi interrompida. Envie outra mensagem para continuar."
        default:
            return nil
        }
    }

    func control(_ command: TelegramCommandText, jobID: String) async -> String {
        do {
            switch command.name {
            case "/start", "/help":
                return """
                Katus — uma conversa contínua, acessível apenas pela sua conta.
                Envie texto, fotos, documentos, vídeos, áudios ou mensagens de voz (até 20 MB por arquivo). Álbuns e legendas são preservados; áudios de até 10 minutos são transcritos quando possível.
                Você também pode pedir ao agente que envie arquivos pelo bot (até 50 MB). As próximas mensagens aguardam a resposta atual.
                /agent — agentes disponíveis; /agent codex ou /agent automatic
                /new — iniciar uma conversa nova e cancelar a execução anterior
                /compact [foco] — resumir o histórico (aguarda o turno atual)
                /status — estado da conversa
                /stop — parar a execução atual
                /approve ID ou /deny ID — responder a uma permissão
                /answer ID resposta — responder a uma pergunta
                """
            case "/status":
                let job = try engine.store.job(jobID)
                let running = await engine.isRunning(jobID)
                return "Conversa: \(jobID)\nEstado: \(job?.deletedAt != nil ? "excluída; restaure no app" : running ? "em execução" : "aguardando")\nAgente: \(job?.preferredDestination?.rawValue ?? "automatic")"
            case "/stop":
                return await engine.cancel(jobID) ? "Cancelamento solicitado." : "Nenhuma execução em andamento."
            case "/agent":
                let options = await engine.settings().availableDestinations ?? []
                let argument = command.argument.lowercased()
                if argument.isEmpty { return "Agentes: automatic, " + options.map(\.rawValue).joined(separator: ", ") }
                let choice = Destination(alias: argument)
                guard argument == "automatic" || choice.map(options.contains) == true else { return "Agente indisponível. Use /agent para listar os habilitados." }
                _ = try await engine.setDestination(choice, jobID: jobID)
                return "Agente da conversa: \(choice?.rawValue ?? "automatic")."
            case "/approve", "/deny":
                let id = command.argument.trimmingCharacters(in: .whitespacesAndNewlines)
                guard await engine.pendingApprovals().contains(where: { $0.id == id && $0.jobID == jobID }) else { return "Permissão não encontrada ou expirada nesta conversa." }
                let answered = await engine.answerApproval(id, with: command.name == "/approve" ? .allow : .deny)
                return answered ? "Permissão respondida." : "Permissão expirada."
            case "/answer":
                let parts = command.argument.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard parts.count == 2,
                      let question = await engine.pendingQuestions().first(where: { $0.id == parts[0] && $0.jobID == jobID }) else {
                    return "Use /answer ID resposta com uma pergunta pendente desta conversa."
                }
                let answer = String(parts[1])
                let answers: QuestionAnswers
                if question.items.count == 1 { answers = [question.items[0].question: answer] }
                else {
                    guard let decoded = try? JSONDecoder().decode(QuestionAnswers.self, from: Data(answer.utf8)),
                          Set(decoded.keys) == Set(question.items.map(\.question)) else {
                        return "Responda em JSON com uma resposta para cada pergunta: {\"pergunta\":\"resposta\"}."
                    }
                    answers = decoded
                }
                return await engine.answerQuestion(question.id, answers: answers) ? "Resposta enviada." : "Pergunta expirada."
            default: return "Use /help."
            }
        } catch { return "Não foi possível executar: \(error.localizedDescription)" }
    }
}

/// Small boundary for exercising the channel without starting real agents or using real credentials.
protocol TelegramEngine: Sendable {
    var store: Store { get }
    func isRunning(_ jobID: String) async -> Bool
    func settings() async -> SettingsInfo
    func submit(_ submission: Submission) async throws -> Job
    func transcribe(wav: Data) async throws -> String
    func compact(_ jobID: String, focus: String?) async throws -> String
    func cancel(_ jobID: String) async -> Bool
    func setDestination(_ destination: Destination?, jobID: String) async throws -> Job
    func pendingApprovals() async -> [Approval]
    func answerApproval(_ id: String, with answer: ApprovalAnswer) async -> Bool
    func pendingQuestions() async -> [UserQuestion]
    func answerQuestion(_ id: String, answers: QuestionAnswers?) async -> Bool
}

extension Engine: TelegramEngine {}
