import Foundation
import Observation

@MainActor
@Observable
final class Estado {
    var enderecos: Enderecos?
    var modo: Modo = .procurando
    var dados: RespostaRoteador?
    var erro: String?
    var atualizadoEm: Date?
    var carregando = false
    /// A tela de velocidade pausa a atualização automática enquanto mede.
    var pausado = false
    /// Ficha de um aparelho aberta: a atualização do app espera, para não perder o que está sendo escrito.
    var fichaAberta = false
    /// Nomes dados no app (MAC → nome). Ficam só no iPhone.
    var nomes: [String: String] = (UserDefaults.standard.dictionary(forKey: Chave.nomes) as? [String: String]) ?? [:]

    /// Esquece onde estão o roteador e o GT-SRV (a rede pode ter mudado).
    func redescobrir() {
        enderecos = nil
    }

    func atualizar() async {
        if carregando { return }
        if Config.token.isEmpty {
            modo = .semToken
            erro = nil
            return
        }
        carregando = true
        defer { carregando = false }
        if enderecos == nil || enderecos?.roteador == nil {
            if dados == nil { modo = .procurando }
            let e = await Rede.descobrir()
            enderecos = e
            modo = e.modo
        }
        guard let base = enderecos?.roteador else {
            erro = modo == .soServidor
                ? "O GT-SRV respondeu, mas o roteador não. Confira se a API do roteador está instalada."
                : "Não achei o roteador nem o GT-SRV. Em casa: Wi-Fi ligado. Fora: Tailscale ligada."
                    + (Rede.ultimaFalha.map { "\n\nÚltimo erro: \($0)" } ?? "")
            return
        }
        do {
            let r = Rede.pedido(Rede.url(base, "/api?a=all"))
            dados = try await Rede.json(RespostaRoteador.self, r)
            atualizadoEm = Date()
            erro = nil
            await registrarPush()
        } catch {
            erro = error.localizedDescription
            enderecos = nil  // procura de novo na próxima vez
        }
    }

    // MARK: ações

    func zerar(dev: String) async {
        guard let base = enderecos?.roteador else { return }
        do {
            _ = try await Rede.dados(Rede.pedido(Rede.url(base, "/api?a=reset&dev=\(dev)")))
            await atualizar()
        } catch {
            erro = error.localizedDescription
        }
    }

    func reiniciar() async throws {
        guard let base = enderecos?.roteador else { throw ErroApp("Roteador não encontrado.") }
        _ = try await Rede.dados(Rede.pedido(Rede.url(base, "/api?a=reboot"), metodo: "POST"))
        dados = nil
        enderecos = nil
    }

    func testeInternetRoteador() async throws -> ResultadoRemoto {
        guard let base = enderecos?.roteador else { throw ErroApp("Roteador não encontrado.") }
        return try await Rede.json(ResultadoRemoto.self,
                                   Rede.pedido(Rede.url(base, "/api?a=wantest&secs=8"), timeout: 75))
    }

    func testeInternetServidor() async throws -> ResultadoRemoto {
        guard let srv = enderecos?.servidor else { throw ErroApp("GT-SRV não encontrado.") }
        return try await Rede.json(ResultadoRemoto.self,
                                   Rede.pedido(Rede.url(srv, "/wantest?secs=8"), timeout: 75, token: false))
    }

    /// Ações do controle de acesso ao Wi-Fi. Devolvem a mensagem de erro, ou nil se deu certo.
    private func acaoAcesso(_ consulta: String) async -> String? {
        guard let base = enderecos?.roteador else { return "Roteador não encontrado." }
        do {
            _ = try await Rede.dados(Rede.pedido(Rede.url(base, "/api?\(consulta)"), metodo: "POST", timeout: 20))
            await atualizar()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Bloqueia (ou libera). No modo "só autorizados", bloquear = tirar da lista de autorizados.
    func bloquear(mac: String, _ bloquear: Bool = true) async -> String? {
        await acaoAcesso("a=\(bloquear ? "block" : "unblock")&mac=\(mac)")
    }

    /// Nome no roteador (o mesmo da tela de IP fixo e do app Mi WiFi). Vazio volta ao nome que o aparelho informa.
    func salvarNome(mac: String, nome: String) async -> String? {
        let n = nome.trimmingCharacters(in: .whitespacesAndNewlines)
        let erro = await acaoAcesso("a=name&mac=\(mac)&name=\(Estado.codificar(n))")
        if erro == nil, nomes[mac] != nil { renomear(mac: mac, para: "") }  // o nome antigo, só do app, sai
        return erro
    }

    func fixarIP(mac: String, ip: String) async -> String? {
        await acaoAcesso("a=static_set&mac=\(mac)&ip=\(Estado.codificar(ip))")
    }

    func desafixarIP(mac: String) async -> String? {
        await acaoAcesso("a=static_del&mac=\(mac)")
    }

    /// Codifica para a URL: só letras e números ASCII passam; o resto (espaço, +, acentos) vira %XX.
    static func codificar(_ s: String) -> String {
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
        return s.addingPercentEncoding(withAllowedCharacters: ok) ?? ""
    }

    /// Autoriza todos os aparelhos conectados agora no Wi-Fi.
    func autorizarConectados() async -> String? {
        await acaoAcesso("a=snapshot")
    }

    /// "deny" (lista de bloqueio), "allow" (só autorizados) ou "approve" (aprovação).
    func definirModo(_ m: String) async -> String? {
        await acaoAcesso("a=mode&m=\(m)")
    }

    /// Tira o aparelho das duas listas (autorizados e bloqueados).
    func esquecer(mac: String) async -> String? {
        await acaoAcesso("a=forget&mac=\(mac)")
    }

    /// Aprova um aparelho (entra na lista de autorizados; no modo aprovação, a rede libera na hora).
    func aprovar(mac: String) async -> String? {
        await acaoAcesso("a=approve&mac=\(mac)")
    }

    // MARK: push

    /// Manda o token de push deste iPhone ao rede-srv (uma vez por sessão e por servidor).
    private var pushEnviado: String?

    func registrarPush() async {
        guard let token = UserDefaults.standard.string(forKey: Chave.tokenPush), !token.isEmpty,
              let srv = enderecos?.servidor else { return }
        let chave = srv.absoluteString + token
        if pushEnviado == chave { return }
        var r = Rede.pedido(Rede.url(srv, "/push/registrar"), metodo: "POST", timeout: 8)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token])
        if (try? await Rede.dados(r)) != nil { pushEnviado = chave }
    }

    var acl: ACL? { dados?.acl }

    var pendentes: [Aparelho] {
        aparelhos.filter { $0.banda == .controle && $0.situacao == .pendente }
    }

    /// Conectados no Wi-Fi agora que ainda não estão na lista de autorizados.
    var naoAutorizados: [Aparelho] {
        guard let acl else { return [] }
        let autorizados = Set(acl.allow)
        return aparelhos.filter { ($0.banda == .g5 || $0.banda == .g2) && !autorizados.contains($0.mac) }
    }

    /// Conectados no Wi-Fi agora que ficariam de fora se o modo "só autorizados" fosse ligado com a lista atual.
    var ficariamDeFora: [Aparelho] {
        guard let acl else { return [] }
        let autorizados = Set(acl.allow)
        return aparelhos.filter { ($0.banda == .g5 || $0.banda == .g2) && !$0.euMesmo && !autorizados.contains($0.mac) }
    }

    func renomear(mac: String, para nome: String) {
        let n = nome.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { nomes[mac] = nil } else { nomes[mac] = n }
        UserDefaults.standard.set(nomes, forKey: Chave.nomes)
    }

    // MARK: dados derivados

    var wan: WanStatus? { dados?.wan }

    var ipPublico: String? { dados?.wan?.ipv4?.first?.address }

    var prefixoIPv6: String? {
        guard let p = dados?.wan6?.prefixos?.first else { return nil }
        if let m = p.mask { return "\(p.address)/\(m)" }
        return p.address
    }

    func porta(dev: String) -> Porta? {
        dados?.ports.first { $0.dev == dev }
    }

    /// Wi-Fi, tabela da bridge, DHCP, ARP e trafficd juntos numa lista (Compartilhado/Combinar.swift).
    var aparelhos: [Aparelho] {
        guard let d = dados else { return [] }
        return Combinar.aparelhos(d, nomes: nomes)
    }
}
