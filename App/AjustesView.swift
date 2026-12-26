import SwiftUI

struct AjustesView: View {
    @Environment(Estado.self) private var estado
    @AppStorage(Chave.token) private var token = ""
    @AppStorage(Chave.roteador) private var roteador = Padrao.roteador
    @AppStorage(Chave.servidorLAN) private var servidorLAN = Padrao.servidorLAN
    @AppStorage(Chave.servidorTS) private var servidorTS = Padrao.servidorTS
    @State private var testando = false
    @ObservedObject private var relogio = PonteRelogio.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Token do roteador", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } header: {
                    Text("Acesso")
                } footer: {
                    Text("Aparece no fim da instalação da API no roteador. Para ver de novo, no SSH: cat /etc/netmon/token")
                }

                Section {
                    campo("Roteador", $roteador, Padrao.roteador)
                    campo("GT-SRV em casa", $servidorLAN, Padrao.servidorLAN)
                    campo("GT-SRV pela Tailscale", $servidorTS, Padrao.servidorTS)
                } header: {
                    Text("Endereços")
                } footer: {
                    Text("Em casa o app fala direto com o roteador. Fora, passa pelo GT-SRV, pela Tailscale (que precisa estar ligada no iPhone).")
                }

                Section {
                    HStack {
                        Label(estado.modo.texto, systemImage: estado.modo.icone)
                        Spacer()
                        if testando { ProgressView() }
                    }
                    Button("Procurar de novo") {
                        Task {
                            testando = true
                            estado.redescobrir()
                            await estado.atualizar()
                            testando = false
                        }
                    }
                    .disabled(testando)
                    if let e = estado.erro {
                        Text(e).font(.footnote).foregroundStyle(Tema.laranja)
                    }
                } header: {
                    Text("Conexão")
                }

                Section {
                    LabeledContent("App no relógio", value: situacaoRelogio)
                    LabeledContent("Ajustes enviados", value: relogio.envio)
                    LabeledContent("Último pedido", value: relogio.ultimoPedido ?? "nenhum ainda")
                } header: {
                    Text("Apple Watch")
                } footer: {
                    Text("O relógio pergunta ao iPhone. Se ele não atender, tenta o roteador direto, pelo Wi-Fi de casa; para isso, o token e o endereço são enviados a ele.")
                }

                Section {
                    LabeledContent("Nomes guardados só neste iPhone", value: "\(estado.nomes.count)")
                    if !estado.nomes.isEmpty {
                        Button("Esquecer esses nomes (ficam os do roteador)", role: .destructive) {
                            for mac in estado.nomes.keys { estado.renomear(mac: mac, para: "") }
                        }
                    }
                    LabeledContent("Versão", value: versao)
                    LabeledContent("Build", value: "\(BuildInfo.run) · \(BuildInfo.commit) · \(BuildInfo.date)")
                    LinhaAtualizacao()
                } header: {
                    Text("App")
                }
            }
            .navigationTitle("Ajustes")
            .telaEscura()
            .onChange(of: token) { _, _ in
                estado.redescobrir()
                relogio.mandarAjustes()
            }
            .onChange(of: roteador) { _, _ in
                estado.redescobrir()
                relogio.mandarAjustes()
            }
            .onChange(of: servidorLAN) { _, _ in estado.redescobrir() }
            .onChange(of: servidorTS) { _, _ in estado.redescobrir() }
        }
    }

    private func campo(_ rotulo: String, _ valor: Binding<String>, _ padrao: String) -> some View {
        LabeledContent(rotulo) {
            TextField(padrao, text: valor)
                .multilineTextAlignment(.trailing)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
        }
    }

    private var situacaoRelogio: String {
        switch relogio.situacao {
        case .conferindo: return "conferindo…"
        case .semRelogio: return "sem relógio pareado"
        case .faltaInstalar: return "não instalado"
        case .instalado: return "instalado"
        }
    }

    private var versao: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}
