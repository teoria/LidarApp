import Foundation
import Testing
@testable import LidarCore

@Test func siteAddressNeverSendsThePasswordInTheClear() throws {
    #expect(try SiteClient(address: " planta.exemplo.com/entrar?x=1 ").server.absoluteString == "https://planta.exemplo.com")
    #expect(try SiteClient(address: "http://localhost:3000").server.port == 3000)
    for bad in ["http://planta.exemplo.com", "ftp://localhost", "https://eu:senha@planta.exemplo.com", "", "http://localhost.exemplo.com"] {
        #expect(throws: SiteClient.Failure.self, "\(bad)") { try SiteClient(address: bad) }
    }
}

/// Contra o servidor de verdade: `scripts/testar_envio.sh` o liga e cria a conta de teste.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SITE_TESTE"] != nil))
func projectGoesToTheSiteAndConflictsAsk() async throws {
    let env = ProcessInfo.processInfo.environment
    var site = try SiteClient(address: env["SITE_TESTE"]!)
    await #expect(throws: SiteClient.Failure.self) { _ = try await site.signIn(email: env["SITE_EMAIL"]!, password: "senha que não é esta", device: "Teste") }
    site.token = try await site.signIn(email: env["SITE_EMAIL"]!, password: env["SITE_SENHA"]!, device: "Teste")

    let s = SyntheticRoom()
    var project = Project(name: "Casa d'Ávila")
    project.upsert(try await RoomProcessor().process(s.scan, frames: s, name: "Sala"))
    let first = try await site.upload(project, over: .new)
    #expect(try await site.upload(project, over: .known(first)) == first)
    project.address = "Rua de teste"
    let second = try await site.upload(project, over: .known(first))
    #expect(second != first)
    project.address = "Outra rua"
    do { _ = try await site.upload(project, over: .known(first)); Issue.record("devia pedir confirmação") }
    catch let e as SiteClient.Failure { #expect(e.needsConfirmation && e.erro == "versao_mais_nova") }
    #expect(try await site.upload(project, over: .replace) != second)
    try await site.signOut()
    do { _ = try await site.upload(project, over: .replace); Issue.record("o token devia ter morrido") }
    catch let e as SiteClient.Failure { #expect(e.erro == "sem_acesso") }
}
