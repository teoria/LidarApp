import LidarCore
import Security
import SwiftUI

/// Envia o projeto processado para o site, de onde sai o link do cliente. Nada sobe sem o toque em Enviar.
struct SiteView: View {
    let projectID: UUID
    @Environment(Library.self) private var library
    @Environment(\.openURL) private var openURL
    @AppStorage("site.endereco") private var address = ""
    @AppStorage("site.email") private var email = ""
    /// Última versão que este aparelho pôs no site, por projeto.
    @AppStorage("site.versoes") private var versions = Data()
    @State private var password = ""
    @State private var token: String?
    @State private var working = false
    @State private var sent = false
    @State private var error: String?
    @State private var conflict: SiteClient.Failure?

    var body: some View {
        Form {
            if token == nil {
                Section {
                    TextField("Endereço do site", text: $address).keyboardType(.URL).textContentType(.URL)
                    TextField("E-mail", text: $email).keyboardType(.emailAddress).textContentType(.username)
                    SecureField("Senha", text: $password).textContentType(.password)
                    Button("Entrar") { signIn() }.disabled(address.isEmpty || email.isEmpty || password.isEmpty)
                } footer: { Text("Crie a conta no próprio site. A senha não fica guardada no aparelho.") }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            } else if let project = library.project(projectID)?.current {
                Section {
                    LabeledContent("Conta", value: email)
                    LabeledContent("Site", value: address)
                    Button("Sair", role: .destructive) { signOut() }
                }
                Section {
                    Label("Vai: planta, medidas, pontos elétricos, observações, endereço e os dados da prancha.", systemImage: "arrow.up.circle")
                    Label("Não vai: gravação, fotos e mapa do lugar.", systemImage: "lock")
                    if project.rooms.contains(where: { $0.reviewedAt == nil }) {
                        Label("Falta revisar um cômodo. Dá para enviar, mas o link para o cliente só abre depois da revisão.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Button(known == nil ? "Enviar projeto" : "Enviar atualização", systemImage: "square.and.arrow.up") { upload(known.map { .known($0) } ?? .new) }
                    if sent { Label("Enviado.", systemImage: "checkmark.circle").foregroundStyle(.green) }
                    if known != nil, let page = try? client().page(projectID) {
                        Button("Abrir no site e criar link para o cliente", systemImage: "safari") { openURL(page) }
                    }
                } header: { Text(project.name) }
            }
        }
        .disabled(working)
        .overlay { if working { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
        .navigationTitle("Site e link do cliente")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { token = Keychain.read(account) }
        .alert("Não deu certo", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        .confirmationDialog(conflict?.wasDeleted == true ? "Este projeto foi apagado do site" : "O site tem outra versão deste projeto", isPresented: .constant(conflict != nil), titleVisibility: .visible) {
            let deleted = conflict?.wasDeleted == true
            Button(deleted ? "Enviar como novo" : "Trocar pela versão deste aparelho", role: deleted ? nil : .destructive) { conflict = nil; upload(deleted ? .new : .replace) }
            Button("Cancelar", role: .cancel) { conflict = nil }
        } message: { Text(conflict?.wasDeleted == true ? "Os links antigos não voltam." : "A versão que está lá será perdida.") }
    }

    /// O token vale só para o site e a conta que o deram.
    private var account: String { ((try? client().server.absoluteString) ?? "") + "|" + email }
    private func client() throws -> SiteClient { try SiteClient(address: address, token: token) }

    private var known: String? { table[key] }
    private var key: String { account + "|" + projectID.uuidString }
    private var table: [String: String] { (try? JSONDecoder().decode([String: String].self, from: versions)) ?? [:] }
    private func remember(_ etag: String?) { var t = table; t[key] = etag; versions = (try? JSONEncoder().encode(t)) ?? versions }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        sent = false
        Task {
            do { try await work() }
            catch let failure as SiteClient.Failure where failure.needsConfirmation { conflict = failure }
            catch {
                if (error as? SiteClient.Failure)?.erro == "sem_acesso" { Keychain.write(nil, account); token = nil }
                self.error = error.localizedDescription
            }
            working = false
        }
    }
    private func signIn() {
        run {
            email = email.trimmingCharacters(in: .whitespaces)
            // Nome genérico: o do aparelho costuma trazer o nome da pessoa.
            let new = try await SiteClient(address: address).signIn(email: email, password: password, device: UIDevice.current.model)
            password = ""
            guard Keychain.write(new, account) else { throw SiteClient.Failure(erro: "chaves", mensagem: "O aparelho não guardou o acesso. Tente entrar de novo.") }
            token = new
        }
    }
    private func signOut() {
        let old = try? client()
        Keychain.write(nil, account)
        token = nil
        run { try await old?.signOut() }
    }
    private func upload(_ version: SiteClient.Version) {
        guard let project = library.project(projectID)?.current else { return }
        run { remember(try await client().upload(project, over: version)); sent = true }
    }
}

/// Um texto por conta, só neste aparelho.
enum Keychain {
    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "LidarApp.site", kSecAttrAccount: account]
    }
    static func read(_ account: String) -> String? {
        var out: CFTypeRef?
        let q = query(account).merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return (out as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }
    @discardableResult
    static func write(_ value: String?, _ account: String) -> Bool {
        SecItemDelete(query(account) as CFDictionary)
        guard let value else { return true }
        let q = query(account).merging([kSecValueData: Data(value.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
