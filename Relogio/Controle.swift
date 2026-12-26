import Combine
import Foundation
import WatchConnectivity
import WatchKit

/// A resposta de um caminho: o resumo, ou por que não deu.
struct Resposta: Sendable {
    var resumo: Resumo?
    var motivo: String?
    var pelaRede = false
}

/// Aprovar ou recusar um aparelho.
struct Acao: Sendable {
    var nome: String          // "approve" ou "block", como na API do roteador
    var mac: String
}

/// O estado do app do relógio e a escolha do caminho até o roteador (modelo: Ventilador):
///
/// 1. O iPhone, que alcança o roteador em casa e, fora, pela Tailscale.
/// 2. O roteador direto, pelo Wi-Fi de casa, só se o iPhone não atender.
@MainActor
final class Controle: NSObject, ObservableObject {
    static let shared = Controle()

    enum Caminho: Equatable {
        case chamando             // esperando o iPhone (acordar o app dele leva alguns segundos)
        case iphone(String)       // por onde o iPhone fala com o roteador
        case direto               // pelo Wi-Fi do relógio
        case nenhum
    }

    /// O último resumo lido. Fica guardado: ao abrir, a tela já mostra alguma coisa, com a idade.
    @Published private(set) var resumo: Resumo?
    @Published private(set) var caminho = Caminho.chamando
    /// O aparelho que está sendo aprovado ou recusado.
    @Published private(set) var enviando: String?
    @Published private(set) var erro: String?
    /// Sem conexão: o que cada caminho respondeu.
    @Published private(set) var detalhes: [String] = []

    private var ciclo: Task<Void, Never>?
    private var sessao: WCSession { WCSession.default }
    private static let chaveResumo = "ultimoResumo"

    override init() {
        super.init()
        resumo = UserDefaults.standard.data(forKey: Self.chaveResumo)
            .flatMap { try? JSONDecoder().decode(Resumo.self, from: $0) }
    }

    /// O que está na tela acabou de ser lido? Senão, é o último guardado.
    var fresco: Bool {
        switch caminho {
        case .iphone, .direto: return true
        case .chamando, .nenhum: return false
        }
    }

    func ligar() {
        sessao.delegate = self
        sessao.activate()
    }

    // MARK: tela

    func apareceu() {
        ciclo?.cancel()
        ciclo = Task { [weak self] in
            while !Task.isCancelled {
                await self?.conferir()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Pulso abaixado: para de perguntar, mas deixa na tela o que está lá.
    func pausou() {
        ciclo?.cancel()
        ciclo = nil
    }

    func saiu() {
        pausou()
        erro = nil
        detalhes = []
        caminho = .chamando
    }

    // MARK: leitura

    private func conferir() async {
        guard enviando == nil else { return }
        await sessaoPronta()
        let r = await ler()
        guard enviando == nil, !Task.isCancelled else { return }
        if let resumo = r.resumo {
            mostrar(resumo, pelaRede: r.pelaRede)
            erro = nil
        } else {
            caminho = .nenhum
        }
    }

    /// O iPhone primeiro. O Wi-Fi do relógio só entra se ele estiver fora de alcance, ou se não responder em 7 s.
    private func ler() async -> Resposta {
        let espera = sessao.isReachable ? 7 : 0
        var motivos: [Bool: String] = [:]
        let boa = await withTaskGroup(of: Resposta.self) { g -> Resposta? in
            g.addTask { await comPrazo(12) { await self.peloIphone(nil) } }
            g.addTask {
                try? await Task.sleep(for: .seconds(espera))
                if Task.isCancelled { return Resposta(motivo: "interrompido", pelaRede: true) }
                return await comPrazo(12, pelaRede: true) { await self.direto(nil) }
            }
            for await r in g {
                if r.resumo != nil { g.cancelAll(); return r }
                motivos[r.pelaRede] = r.motivo
            }
            return nil
        }
        if let boa { return boa }
        detalhes = explicar(motivos[false], motivos[true])
        return Resposta()
    }

    private func mostrar(_ r: Resumo, pelaRede: Bool) {
        resumo = r
        caminho = pelaRede ? .direto : .iphone(r.via)
        detalhes = []
        if let d = try? JSONEncoder().encode(r) { UserDefaults.standard.set(d, forKey: Self.chaveResumo) }
    }

    private func explicar(_ iphone: String?, _ rede: String?) -> [String] {
        ["iPhone: " + (iphone ?? "não respondeu"), "Wi-Fi do relógio: " + (rede ?? "não respondeu")]
    }

    // MARK: aprovar e recusar

    /// Devolve true só quando o roteador, lido de novo, não mostra mais o aparelho como pendente.
    @discardableResult
    func executar(_ acao: Acao) async -> Bool {
        guard enviando == nil else { return false }
        enviando = acao.mac
        erro = nil
        defer { enviando = nil }
        await sessaoPronta()

        // Um de cada vez: o Wi-Fi do relógio só se o iPhone não der conta.
        var r = await comPrazo(18) { await self.peloIphone(acao) }
        var motivos = [r.motivo]
        if r.resumo == nil {
            r = await comPrazo(18, pelaRede: true) { await self.direto(acao) }
            motivos.append(r.motivo)
        }
        guard let lido = r.resumo else {
            erro = "Não consegui falar com o roteador."
            detalhes = explicar(motivos[0], motivos.count > 1 ? motivos[1] : nil)
            WKInterfaceDevice.current().play(.failure)
            return false
        }
        mostrar(lido, pelaRede: r.pelaRede)
        let feito = !lido.pendentes.contains { $0.mac == acao.mac }
        if !feito { erro = "O roteador não confirmou. Tente de novo." }
        WKInterfaceDevice.current().play(feito ? .success : .failure)
        return feito
    }

    // MARK: caminhos

    /// O roteador, sem o iPhone. Só funciona no Wi-Fi de casa.
    private func direto(_ acao: Acao?) async -> Resposta {
        guardarAjustes()
        guard !Config.token.isEmpty else {
            return Resposta(motivo: "o token não chegou. Abra o Rede no iPhone.", pelaRede: true)
        }
        guard let base = await Rede.emCasa() else {
            return Resposta(motivo: "não alcança o roteador (só no Wi-Fi de casa)", pelaRede: true)
        }
        do {
            let r = try await Rede.resumo(base, acao: acao?.nome, mac: acao?.mac ?? "", nomes: [:], via: "em casa")
            return Resposta(resumo: r, pelaRede: true)
        } catch {
            return Resposta(motivo: error.localizedDescription, pelaRede: true)
        }
    }

    /// Pede ao app do iPhone (acorda ele, se preciso). Sem `acao`, só a leitura.
    private func peloIphone(_ acao: Acao?) async -> Resposta {
        guard sessao.activationState == .activated else { return Resposta(motivo: "a sessão não abriu") }
        guard sessao.isReachable else { return Resposta(motivo: "fora de alcance") }
        var mensagem: [String: Any] = [Pedido.quando: Date().timeIntervalSince1970,
                                       Pedido.acao: acao?.nome ?? Pedido.ver]
        if let acao { mensagem[Pedido.mac] = acao.mac }
        let resposta = UmaVez()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { k in
                resposta.guardar(k)
                Self.enviar(mensagem, resposta)
            }
        } onCancel: {
            resposta.entregar(Resposta(motivo: "não respondeu a tempo"))
        }
    }

    // Fora da thread principal: é onde o WatchConnectivity chama as respostas.
    nonisolated private static func enviar(_ mensagem: [String: Any], _ resposta: UmaVez) {
        WCSession.default.sendMessage(mensagem, replyHandler: { d in
            let r = RespostaAoRelogio(dicionario: d)
            resposta.entregar(Resposta(resumo: r.resumo,
                                       motivo: r.resumo == nil ? (r.erro ?? "resposta estranha") : nil))
        }, errorHandler: { e in
            resposta.entregar(Resposta(motivo: "não atendeu (erro \((e as NSError).code))"))
        })
    }

    /// Logo que o app abre, a sessão com o iPhone ainda está subindo.
    private func sessaoPronta() async {
        for _ in 0..<10 where sessao.activationState != .activated {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// O token e o endereço que o iPhone mandou; o sistema guarda o último.
    private func guardarAjustes() {
        AjustesDoRelogio.guardar(sessao.receivedApplicationContext)
    }
}

extension Controle: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        AjustesDoRelogio.guardar(session.receivedApplicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        AjustesDoRelogio.guardar(applicationContext)
    }
}

/// Corta o que passar do prazo: nenhum caminho pode segurar os outros.
func comPrazo(_ segundos: Int, pelaRede: Bool = false,
              _ pergunta: @escaping @Sendable () async -> Resposta) async -> Resposta {
    await withTaskGroup(of: Resposta.self) { g in
        g.addTask(operation: pergunta)
        g.addTask {
            try? await Task.sleep(for: .seconds(segundos))
            return Resposta(motivo: "não respondeu em \(segundos) s", pelaRede: pelaRede)
        }
        let r = await g.next() ?? Resposta(pelaRede: pelaRede)
        g.cancelAll()
        return r
    }
}

/// Entrega só a primeira resposta: a do iPhone, o erro ou a desistência.
private final class UmaVez: @unchecked Sendable {
    private let trava = NSLock()
    private var k: CheckedContinuation<Resposta, Never>?
    private var adiantada: Resposta?
    private var acabou = false

    func guardar(_ k: CheckedContinuation<Resposta, Never>) {
        trava.lock()
        if let r = adiantada {               // desistiram antes de começar
            trava.unlock()
            k.resume(returning: r)
            return
        }
        self.k = k
        trava.unlock()
    }

    func entregar(_ r: Resposta) {
        trava.lock()
        guard !acabou else { trava.unlock(); return }
        acabou = true
        let quem = k
        k = nil
        if quem == nil { adiantada = r }
        trava.unlock()
        quem?.resume(returning: r)
    }
}
