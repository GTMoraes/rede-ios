import Foundation

// Usado pelo app do iPhone e pelo do relógio.

struct ErroApp: LocalizedError {
    let mensagem: String
    init(_ m: String) { mensagem = m }
    var errorDescription: String? { mensagem }
}

// MARK: - formatação

enum Fmt {
    static func mbps(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        if v >= 100 { return String(format: "%.0f", v) }
        if v >= 10 { return String(format: "%.1f", v) }
        return String(format: "%.2f", v)
    }

    static func duracao(_ s: Double?) -> String {
        guard let s, s.isFinite, s >= 0 else { return "—" }
        let t = Int(s)
        let d = t / 86400, h = t % 86400 / 3600, m = t % 3600 / 60
        if d > 0 { return "\(d) d \(h) h" }
        if h > 0 { return "\(h) h \(m) min" }
        if m > 0 { return "\(m) min" }
        return "\(t) s"
    }

    static func bytes(_ b: Double?) -> String {
        guard let b, b.isFinite else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .binary)
    }

    /// Taxa em bytes por segundo, mostrada em bits (como os planos de internet).
    static func taxa(_ bps: Double?) -> String {
        guard let bps, bps.isFinite, bps > 0 else { return "0" }
        let bits = bps * 8
        if bits >= 1e6 { return String(format: "%.1f Mb/s", bits / 1e6) }
        if bits >= 1e3 { return String(format: "%.0f kb/s", bits / 1e3) }
        return String(format: "%.0f b/s", bits)
    }

    static func ms(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        return String(format: "%.0f ms", v)
    }
}
