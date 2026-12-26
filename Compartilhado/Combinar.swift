import Foundation

/// A resposta do roteador transformada na lista de aparelhos que as telas mostram (iPhone e relógio).
enum Combinar {
    /// Junta Wi-Fi, tabela da bridge, DHCP, ARP e trafficd numa lista de aparelhos.
    /// `nomes` são os dados só no iPhone (MAC → nome), de antes de os nomes irem para o roteador.
    static func aparelhos(_ d: RespostaRoteador, nomes: [String: String]) -> [Aparelho] {
        var ipPorMac: [String: String] = [:]
        var nomePorMac: [String: String] = [:]
        for a in d.arp { ipPorMac[a.mac] = a.ip }
        for l in d.leases {
            ipPorMac[l.mac] = l.ip
            nomePorMac[l.mac] = l.name
        }
        var traffic: [String: DispositivoTraffic] = [:]
        for (k, v) in d.devices ?? [:] { traffic[k.lowercased()] = v }

        var fixoPorMac: [String: String] = [:]
        for f in d.fixos { fixoPorMac[f.mac.lowercased()] = f.ip }

        /// Nome que o aparelho informa (DHCP, banco da Xiaomi ou trafficd), sem o dado pelo usuário.
        func nomeRede(_ mac: String) -> String {
            let semPontos = mac.replacingOccurrences(of: ":", with: "")
            for candidato in [nomePorMac[mac], d.names[mac]?.oname, traffic[mac]?.hostname] {
                if let c = candidato, !c.isEmpty, c.lowercased() != semPontos { return c }
            }
            return ""
        }

        /// Nome dado pelo usuário (no app, antigo, ou no roteador).
        func apelido(_ mac: String) -> String? {
            if let n = nomes[mac], !n.isEmpty { return n }
            if let n = d.names[mac]?.nick, !n.isEmpty { return n }
            return nil
        }

        func montar(_ mac: String, banda: Banda) -> Aparelho {
            let t = traffic[mac]
            let rede = nomeRede(mac)
            let ip = ipPorMac[mac] ?? t?.ip_list?.first?.ip
            var a = Aparelho(mac: mac, nome: apelido(mac) ?? (rede.isEmpty ? "Sem nome" : rede),
                             nomeRede: rede, ip: ip, banda: banda)
            a.ipFixo = fixoPorMac[mac]
            a.fabricante = Fabricantes.descricao(mac)
            a.baixando = t?.ip_list?.first?.tx_rate
            a.enviando = t?.ip_list?.first?.rx_rate
            if let o = t?.online_timer, banda == .cabo { a.conectado = Fmt.duracao(o) }
            return a
        }

        var lista: [Aparelho] = []
        let eu = d.me
        // bloqueado que ainda aparece conectado (o chip leva um instante para derrubar) não entra nas bandas
        var vistos = d.acl.soAutorizados ? Set<String>() : Set(d.acl.deny)
        var conectados = Set<String>()
        let pendentes = Set(d.acl.pendentes.map { $0.mac.lowercased() })
        for (banda, clientes) in [(Banda.g5, d.wifi.g5), (Banda.g2, d.wifi.g2)] {
            for c in clientes where !vistos.contains(c.mac) {
                vistos.insert(c.mac)
                var a = montar(c.mac, banda: banda)
                a.rssi = c.rssi
                a.taxaTx = c.tx
                a.taxaRx = c.rx
                a.conectado = c.assoc
                a.modo = c.mode
                a.online = true
                a.euMesmo = c.mac == eu
                if pendentes.contains(c.mac) { a.situacao = .pendente }
                conectados.insert(c.mac)
                lista.append(a)
            }
        }
        for f in d.fdb where f.dev.hasPrefix("eth") && !vistos.contains(f.mac) {
            vistos.insert(f.mac)
            var a = montar(f.mac, banda: .cabo)
            if let p = d.ports.first(where: { $0.dev == f.dev }) {
                a.porta = p.label.isEmpty ? p.port : "\(p.port) · \(p.label)"
            } else {
                a.porta = f.dev
            }
            a.online = true
            a.dev = f.dev
            lista.append(a)
        }
        // aba Controle: as listas que valem no modo atual, conectados ou não
        var itens: [(String, Situacao)] = []
        switch d.acl.mode {
        case "approve":
            for mac in pendentes.sorted() { itens.append((mac, Situacao.pendente)) }
            for mac in d.acl.allow { itens.append((mac, Situacao.autorizado)) }
            for mac in d.acl.deny { itens.append((mac, Situacao.bloqueado)) }
        case "allow":
            for mac in d.acl.allow { itens.append((mac, Situacao.autorizado)) }
        default:
            for mac in d.acl.deny { itens.append((mac, Situacao.bloqueado)) }
        }
        if d.acl.aprovacao {
            for t in d.acl.historico ?? [] { itens.append((t.mac.lowercased(), Situacao.tentativa)) }
        }
        var tentativas: [String: Tentativa] = [:]
        for t in d.acl.historico ?? [] { tentativas[t.mac.lowercased()] = t }
        var naLista = Set<String>()
        for (mac, situacao) in itens where !naLista.contains(mac) {
            naLista.insert(mac)
            var a = montar(mac, banda: .controle)
            a.online = conectados.contains(mac)
            a.euMesmo = mac == eu
            a.situacao = situacao
            if situacao == .tentativa, let t = tentativas[mac] {
                a.ultimaVez = Date(timeIntervalSince1970: t.last)
                a.vezes = t.vezes
                if a.nome == "Sem nome" && !t.nome.isEmpty { a.nome = t.nome }
                a.porta = t.banda == "5g" ? "5 GHz" : "2,4 GHz"
            }
            lista.append(a)
        }
        return lista.sorted {
            // na aba Controle, os pendentes vêm primeiro
            let o0 = $0.situacao?.rawValue ?? 1, o1 = $1.situacao?.rawValue ?? 1
            if $0.banda == .controle && $1.banda == .controle && o0 != o1 { return o0 < o1 }
            if $0.nome == "Sem nome" && $1.nome != "Sem nome" { return false }
            if $1.nome == "Sem nome" && $0.nome != "Sem nome" { return true }
            return $0.nome.localizedCaseInsensitiveCompare($1.nome) == .orderedAscending
        }
    }
}
