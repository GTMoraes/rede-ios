import Combine
import Foundation
import UIKit
import WatchConnectivity

/// O lado do iPhone na conversa com o app do relógio (modelo: Ventilador).
///
/// O relógio pede, o iPhone lê o roteador (em casa ou pela Tailscale) e responde com o resumo pronto. O pedido acorda este
/// app em segundo plano, então ele não precisa estar aberto. O iPhone também manda ao relógio o token e o endereço do
/// roteador, para ele se virar no Wi-Fi de casa quando o iPhone não atende.
@MainActor
final class PonteRelogio: NSObject, ObservableObject {
    static let shared = PonteRelogio()

    enum Situacao { case conferindo, semRelogio, faltaInstalar, instalado }
    @Published private(set) var situacao = Situacao.conferindo
    /// O último pedido do relógio, para conferir em Ajustes se ele está chegando.
    @Published private(set) var ultimoPedido: String?
    @Published private(set) var envio = "ainda não"

    /// Onde o roteador respondeu da última vez: vale por 1 min, para não procurar a cada pedido.
    private var achado: (base: URL, modo: Modo, em: Date)?

    /// Chamado no init do app, antes de qualquer tela: acordado pelo relógio, o app roda sem tela nenhuma.
    func ligar() {
        guard WCSession.isSupported() else { situacao = .semRelogio; return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func conferir() {
        let s = WCSession.default
        guard s.activationState == .activated else { situacao = .conferindo; return }
        situacao = !s.isPaired ? .semRelogio : (s.isWatchAppInstalled ? .instalado : .faltaInstalar)
        mandarAjustes()
    }

    /// Chamado também pelos Ajustes, quando o token ou o endereço do roteador muda.
    func mandarAjustes() {
        achado = nil
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return }
        guard !Config.token.isEmpty else { envio = "falta o token aqui"; return }
        do {
            try s.updateApplicationContext(AjustesDoRelogio.contexto)
            envio = "token e endereço do roteador"
        } catch {
            envio = "não foi (erro \((error as NSError).code))"
        }
    }

    private func atender(_ acao: String, mac: String, feitoEm quando: Double?) async -> RespostaAoRelogio {
        // Acordado em segundo plano, o app tem poucos segundos: pede mais ao iOS.
        let tarefa = UIApplication.shared.beginBackgroundTask(withName: "relogio")
        defer { UIApplication.shared.endBackgroundTask(tarefa) }
        let inicio = Date()
        let r: RespostaAoRelogio
        if Config.token.isEmpty {
            r = RespostaAoRelogio(erro: "falta o token no Rede do iPhone")
        } else if acao != Pedido.ver, inicio.timeIntervalSince1970 - (quando ?? 0) > 9 {
            r = RespostaAoRelogio(erro: "o pedido chegou tarde ao iPhone")
        } else {
            r = await pedirAoRoteador(acao == Pedido.ver ? nil : acao, mac: mac)
        }
        let hora = Date().formatted(date: .omitted, time: .standard)
        ultimoPedido = "\(hora) · \(r.resumo?.via ?? r.erro ?? "") · "
            + String(format: "%.1f s", Date().timeIntervalSince(inicio))
        return r
    }

    private func pedirAoRoteador(_ acao: String?, mac: String) async -> RespostaAoRelogio {
        let guardado = achado.flatMap { Date().timeIntervalSince($0.em) < 60 ? $0 : nil }
        if guardado == nil {
            guard let novo = await Rede.acharRoteador() else {
                return RespostaAoRelogio(erro: "não alcança o roteador")
            }
            achado = (novo.base, novo.modo, Date())
        }
        guard let onde = achado else { return RespostaAoRelogio(erro: "não alcança o roteador") }
        let nomes = UserDefaults.standard.dictionary(forKey: Chave.nomes) as? [String: String] ?? [:]
        do {
            let resumo = try await Rede.resumo(onde.base, acao: acao, mac: mac, nomes: nomes,
                                               via: onde.modo == .casa ? "em casa" : "Tailscale")
            achado?.em = Date()
            return RespostaAoRelogio(resumo: resumo)
        } catch {
            achado = nil
            // o endereço guardado pode ser de outra rede (saiu ou chegou em casa): uma leitura tenta de novo na hora
            if guardado != nil, acao == nil { return await pedirAoRoteador(nil, mac: mac) }
            return RespostaAoRelogio(erro: error.localizedDescription)
        }
    }
}

// Estes avisos chegam fora da thread principal.
extension PonteRelogio: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.conferir() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.conferir() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Trocou de relógio: liga a sessão do novo.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let acao = message[Pedido.acao] as? String ?? Pedido.ver
        let mac = message[Pedido.mac] as? String ?? ""
        let quando = message[Pedido.quando] as? Double
        Task { @MainActor in
            let r = await self.atender(acao, mac: mac, feitoEm: quando)
            replyHandler(r.dicionario)
        }
    }
}
