import Foundation

/// Fala com o site do LidarApp. Só sobe o projeto já processado; a gravação e as fotos ficam no aparelho. Ver docs/spec-servidor.md.
public struct SiteClient: Sendable {
    public let server: URL
    public var token: String?

    public struct Failure: LocalizedError, Decodable, Sendable {
        /// Código estável do servidor, como `versao_mais_nova`.
        public var erro: String
        public var mensagem: String
        public init(erro: String, mensagem: String) { (self.erro, self.mensagem) = (erro, mensagem) }
        public var errorDescription: String? { mensagem }
        /// O que está no site mudou, ou sumiu, sem este aparelho saber. Trocar é decisão de quem usa.
        public var needsConfirmation: Bool { ["versao_mais_nova", "falta_versao", "apagado_no_servidor"].contains(erro) }
        public var wasDeleted: Bool { erro == "apagado_no_servidor" }
    }
    /// O que fazer com o que já está no site.
    public enum Version: Equatable, Sendable { case new, known(String), replace }

    /// Aceita o endereço como a pessoa digita. Fora do próprio computador, só com https: a senha passa por aqui.
    public init(address: String, token: String? = nil) throws {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty, parts.user == nil, let scheme = parts.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1"].contains(host)) else {
            throw Failure(erro: "endereco", mensagem: "O endereço do site precisa começar com https.")
        }
        var clean = URLComponents()
        (clean.scheme, clean.host, clean.port) = (scheme, host, parts.port)
        server = clean.url!
        self.token = token
    }

    public func signIn(email: String, password: String, device: String) async throws -> String {
        struct Answer: Decodable { var token: String }
        let body = try Foundation.JSONEncoder().encode(["email": email, "senha": password, "nome": device])
        return try Foundation.JSONDecoder().decode(Answer.self, from: try await send("POST", "api/aparelhos", body: body)).token
    }
    public func signOut() async throws { _ = try await send("DELETE", "api/aparelhos/atual") }

    /// Envia ou atualiza o projeto. Devolve a versão que ficou no site, para mandar no próximo envio.
    public func upload(_ project: Project, over version: Version) async throws -> String {
        struct Answer: Decodable { var etag: String }
        let match: String? = switch version { case .new: nil; case .known(let etag): etag; case .replace: "*" }
        let data = try await send("PUT", "api/projetos/\(project.id.uuidString)", body: JSON.encoder.encode(project), match: match)
        return try Foundation.JSONDecoder().decode(Answer.self, from: data).etag
    }
    public func page(_ project: UUID) -> URL { server.appending(path: "projetos/\(project.uuidString)") }

    private func send(_ method: String, _ path: String, body: Data? = nil, match: String? = nil) async throws -> Data {
        var request = URLRequest(url: server.appending(path: path), timeoutInterval: 30)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let match { request.setValue(match, forHTTPHeaderField: "If-Match") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw (try? Foundation.JSONDecoder().decode(Failure.self, from: data)) ?? Failure(erro: "resposta", mensagem: "O endereço respondeu, mas não parece ser o site do LidarApp (código \(status)).")
        }
        return data
    }

    /// Um desvio levaria a senha ou o token para outro lugar.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
