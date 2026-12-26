import Foundation

/// O que o relógio mostra. O iPhone monta e manda pelo WatchConnectivity; sem o iPhone, o próprio relógio monta a partir
/// da resposta do roteador, com o mesmo código.
struct Resumo: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Hashable, Sendable {
        var mac: String
        var nome: String
        var ip: String?
        /// Fabricante, quando o aparelho não tem nome.
        var detalhe: String?
        /// Conectado, mas em quarentena até ser aprovado.
        var pendente = false
        var id: String { mac }
    }

    /// Uma banda do Wi-Fi ou uma porta de cabo com o que está atrás dela (o roteador IoT, o GT-SRV…).
    struct Grupo: Codable, Equatable, Identifiable, Hashable, Sendable {
        var id: String
        var titulo: String
        var detalhe: String?
        var itens: [Item]
        var cabo: Bool
    }

    var internet: Bool
    /// Há quantos segundos a conexão está de pé.
    var internetHa: Double?
    /// Velocidade da porta WAN, em Mb/s. nil: sem link.
    var wan: Int?
    var quedas: Int
    /// O modo do controle de acesso ao Wi-Fi, por extenso.
    var acesso: String
    var pendentes: [Item]
    var grupos: [Grupo]
    /// Por onde quem montou alcançou o roteador.
    var via: String
    var quando: Date

    func total(cabo: Bool) -> Int {
        grupos.filter { $0.cabo == cabo }.reduce(0) { $0 + $1.itens.count }
    }
}

extension Resumo {
    /// A porta da internet.
    private static let portaWAN = "eth1"

    init(_ d: RespostaRoteador, nomes: [String: String], via: String) {
        let todos = Combinar.aparelhos(d, nomes: nomes)

        func item(_ a: Aparelho) -> Item {
            Item(mac: a.mac, nome: a.nome, ip: a.ip, detalhe: a.nome == "Sem nome" ? a.fabricante : nil,
                 pendente: a.situacao == .pendente)
        }
        func daBanda(_ b: Banda) -> [Aparelho] { todos.filter { $0.banda == b } }

        var grupos = [
            Grupo(id: "5g", titulo: "5 GHz", detalhe: nil, itens: daBanda(.g5).map(item), cabo: false),
            Grupo(id: "2g", titulo: "2,4 GHz", detalhe: nil, itens: daBanda(.g2).map(item), cabo: false),
        ]
        let noCabo = daBanda(.cabo)
        for p in d.ports where p.dev != Self.portaWAN {
            let itens = noCabo.filter { $0.dev == p.dev }.map(item)
            if itens.isEmpty { continue }
            grupos.append(Grupo(id: p.dev, titulo: p.label.isEmpty ? p.port : p.label,
                                detalhe: p.label.isEmpty ? nil : p.port, itens: itens, cabo: true))
        }

        let wan = d.ports.first { $0.dev == Self.portaWAN }
        self.init(
            internet: d.wan?.up == true,
            internetHa: d.wan?.uptime,
            wan: wan?.up == true ? wan?.speed : nil,
            quedas: wan?.drops ?? 0,
            acesso: d.acl.nomeDoModo,
            pendentes: (daBanda(.g5) + daBanda(.g2)).filter { $0.situacao == .pendente }.map(item),
            grupos: grupos,
            via: via,
            quando: Date())
    }
}

/// As mensagens do relógio para o iPhone e a resposta.
enum Pedido {
    static let acao = "acao"            // "ver", "approve" ou "block"
    static let mac = "mac"
    /// Hora do pedido: o iPhone descarta comando atrasado, para não desfazer um mais novo.
    static let quando = "quando"
    static let ver = "ver"
}

struct RespostaAoRelogio: Sendable {
    var resumo: Resumo?
    var erro: String?

    var dicionario: [String: Any] {
        var d: [String: Any] = [:]
        if let resumo, let dados = try? JSONEncoder().encode(resumo) { d["resumo"] = dados }
        if let erro { d["erro"] = erro }
        return d
    }

    init(resumo: Resumo? = nil, erro: String? = nil) {
        self.resumo = resumo
        self.erro = erro
    }

    init(dicionario d: [String: Any]) {
        resumo = (d["resumo"] as? Data).flatMap { try? JSONDecoder().decode(Resumo.self, from: $0) }
        erro = d["erro"] as? String
    }
}

/// O que o iPhone manda ao relógio para ele falar com o roteador sozinho, no Wi-Fi de casa. O relógio guarda nas mesmas
/// chaves do iPhone, e o `Config` funciona igual nos dois. Ninguém digita token no relógio.
enum AjustesDoRelogio {
    static var contexto: [String: Any] { [Chave.token: Config.token, Chave.roteador: Config.roteador] }

    static func guardar(_ c: [String: Any]) {
        guard let token = c[Chave.token] as? String, let roteador = c[Chave.roteador] as? String else { return }
        UserDefaults.standard.set(token, forKey: Chave.token)
        UserDefaults.standard.set(roteador, forKey: Chave.roteador)
    }
}
