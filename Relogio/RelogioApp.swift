import SwiftUI
import UserNotifications
import WatchKit

@main
struct RelogioApp: App {
    @WKApplicationDelegateAdaptor(Delegado.self) private var delegado

    init() { Controle.shared.ligar() }

    var body: some Scene {
        WindowGroup { TelaPrincipal() }
    }
}

/// O aviso de aparelho novo chega ao relógio pelo iPhone, com Aprovar e Recusar. Se o watchOS entregar o toque a este app,
/// e não ao do iPhone, ele também sabe responder.
final class Delegado: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let mac = response.notification.request.content.userInfo["mac"] as? String ?? ""
        guard !mac.isEmpty else { return }
        switch response.actionIdentifier {
        case "APROVAR": await Controle.shared.executar(Acao(nome: "approve", mac: mac))
        case "RECUSAR": await Controle.shared.executar(Acao(nome: "block", mac: mac))
        default: break                   // abre o app: os pendentes ficam logo no alto
        }
    }
}

enum Cor {
    static let azul = Color(red: 0.25, green: 0.62, blue: 1.00)
    static let verde = Color(red: 0.20, green: 0.74, blue: 0.42)
    static let laranja = Color(red: 0.95, green: 0.58, blue: 0.20)
    static let vermelho = Color(red: 0.93, green: 0.30, blue: 0.30)
}

// MARK: - tela principal

struct TelaPrincipal: View {
    @ObservedObject private var c = Controle.shared
    @Environment(\.scenePhase) private var fase

    var body: some View {
        NavigationStack {
            List {
                if let r = c.resumo {
                    Section { CartaoInternet(r: r, fresco: c.fresco) }
                    if !r.pendentes.isEmpty { pendentes(r) }
                    Section { aparelhos(r) }
                } else if c.caminho == .chamando {
                    Section { ProgressView().frame(maxWidth: .infinity) }
                }
                Section { rodape }.listRowBackground(Color.clear)
            }
            .navigationTitle("Rede")
        }
        .tint(Cor.azul)
        .onChange(of: fase, initial: true) { _, nova in
            switch nova {
            case .active: c.apareceu()
            case .inactive: c.pausou()
            case .background: c.saiu()
            @unknown default: break
            }
        }
    }

    private func pendentes(_ r: Resumo) -> some View {
        Section {
            ForEach(r.pendentes) { p in
                NavigationLink {
                    TelaPendente(item: p)
                } label: {
                    LinhaItem(item: p)
                }
            }
        } header: {
            Text("Pedindo acesso").foregroundStyle(Cor.laranja)
        }
    }

    private func aparelhos(_ r: Resumo) -> some View {
        NavigationLink {
            TelaGrupos()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Aparelhos").font(.headline)
                Text("\(r.total(cabo: false)) no Wi-Fi · \(r.total(cabo: true)) no cabo")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var rodape: some View {
        VStack(spacing: 3) {
            Text(legenda).font(.caption2).foregroundStyle(.secondary)
            if let e = c.erro { Text(e).font(.caption2).foregroundStyle(Cor.laranja) }
            ForEach(c.detalhes, id: \.self) { linha in
                Text(linha).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text("build \(BuildInfo.run) · \(BuildInfo.commit)")
                .font(.system(size: 10).monospaced())
                .foregroundStyle(.tertiary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var legenda: String {
        let idade = c.resumo.map { " · dados de há " + Fmt.duracao(Date().timeIntervalSince($0.quando)) } ?? ""
        switch c.caminho {
        case .chamando: return "chamando o iPhone…" + idade
        case .iphone(let via): return "pelo iPhone · " + via
        case .direto: return "direto, pelo Wi-Fi"
        case .nenhum: return "sem conexão" + idade
        }
    }
}

struct CartaoInternet: View {
    let r: Resumo
    /// false: é o último resumo guardado, não o de agora.
    let fresco: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(cor).frame(width: 9, height: 9)
                Text(r.internet ? "Internet" : "Sem internet").font(.headline)
            }
            if r.internet, let ha = r.internetHa {
                Text("há " + Fmt.duracao(ha)).font(.caption).foregroundStyle(.secondary)
            }
            Text(porta).font(.caption2).foregroundStyle(avisoNaPorta ? Cor.laranja : .secondary)
            Text("Wi-Fi: " + r.acesso.lowercased()).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var cor: Color {
        if !fresco { return .gray }
        return r.internet ? Cor.verde : Cor.vermelho
    }

    /// Link abaixo de 1000 ou quedas: foi assim que o cabo ruim se mostrou.
    private var avisoNaPorta: Bool { (r.wan ?? 0) < 1000 || r.quedas > 0 }

    private var porta: String {
        let link = r.wan.map { "\($0) Mb/s" } ?? "sem link"
        return "WAN \(link) · \(r.quedas) queda\(r.quedas == 1 ? "" : "s")"
    }
}

struct LinhaItem: View {
    let item: Resumo.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.nome)
                .font(.body.weight(.medium))
                .foregroundStyle(item.nome == "Sem nome" ? .secondary : .primary)
            if let d = item.detalhe { Text(d).font(.caption2).foregroundStyle(.secondary) }
            Text(item.ip ?? "sem IP").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            if item.pendente {
                Text("aguardando aprovação").font(.caption2).foregroundStyle(Cor.laranja)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - aprovar ou recusar

struct TelaPendente: View {
    let item: Resumo.Item
    @ObservedObject private var c = Controle.shared
    @Environment(\.dismiss) private var fechar

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                LinhaItem(item: item).frame(maxWidth: .infinity, alignment: .leading)
                Text(item.mac).font(.system(size: 11).monospaced()).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if c.enviando == item.mac {
                    ProgressView().padding(.vertical, 12)
                } else {
                    botao("Aprovar", "checkmark", Cor.verde, "approve")
                    botao("Recusar", "hand.raised.fill", Cor.vermelho, "block")
                }
                if let e = c.erro {
                    Text(e).font(.caption2).foregroundStyle(Cor.laranja).multilineTextAlignment(.center)
                }
            }
        }
        .navigationTitle("Acesso")
    }

    private func botao(_ titulo: String, _ icone: String, _ cor: Color, _ acao: String) -> some View {
        Button {
            Task {
                if await c.executar(Acao(nome: acao, mac: item.mac)) { fechar() }
            }
        } label: {
            Label(titulo, systemImage: icone).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(cor)
        .disabled(c.enviando != nil)
    }
}

// MARK: - aparelhos

/// As bandas do Wi-Fi e as portas de cabo, cada uma com o que está atrás dela.
struct TelaGrupos: View {
    @ObservedObject private var c = Controle.shared

    var body: some View {
        List {
            secao("Wi-Fi", "wifi", grupos(cabo: false))
            secao("Cabo", "cable.connector", grupos(cabo: true))
        }
        .navigationTitle("Aparelhos")
    }

    private func grupos(cabo: Bool) -> [Resumo.Grupo] {
        (c.resumo?.grupos ?? []).filter { $0.cabo == cabo }
    }

    private func secao(_ titulo: String, _ icone: String, _ grupos: [Resumo.Grupo]) -> some View {
        Section(titulo) {
            ForEach(grupos) { g in
                NavigationLink {
                    TelaGrupo(id: g.id, titulo: g.titulo)
                } label: {
                    HStack {
                        Image(systemName: icone).foregroundStyle(Cor.azul)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(g.titulo)
                            if let d = g.detalhe { Text(d).font(.caption2).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 4)
                        Text("\(g.itens.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }
}

/// Os aparelhos de uma banda ou porta: nome e IP. Acompanha as leituras enquanto está aberta.
struct TelaGrupo: View {
    let id: String
    let titulo: String
    @ObservedObject private var c = Controle.shared

    var body: some View {
        let itens = c.resumo?.grupos.first { $0.id == id }?.itens ?? []
        List {
            if itens.isEmpty { Text("Nenhum aparelho agora.").foregroundStyle(.secondary) }
            ForEach(itens) { LinhaItem(item: $0) }
        }
        .navigationTitle(titulo)
    }
}
