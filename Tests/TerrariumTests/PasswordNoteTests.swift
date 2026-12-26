import Testing
@testable import Terrarium

@Suite struct PasswordNoteTests {
    @MainActor private func note(_ password: String, on image: String, confirm: String? = nil) throws -> String? {
        let m = NewMachineModel()
        m.kind = .linux; m.source = .ready; m.user = "sam"
        m.cloudImage = try #require(CloudImage.named(image))
        m.password = password; m.confirmPassword = confirm ?? password
        if confirm == nil { #expect(m.accountProblem == nil) }   // advice only: never blocks
        return m.passwordNote
    }

    @Test @MainActor func advisesOnShortPasswords() throws {
        #expect(try note("seven77", on: "almalinux-10")?.contains("at least 8") == true)
        #expect(try note("eight888", on: "almalinux-10") == nil)
        #expect(try note("five5", on: "debian-13")?.contains("Debian") == true)
        #expect(try note("sixsix", on: "debian-13") == nil)
        #expect(try note("1", on: "alpine-3.25") == "Short password. It may be easy to guess.")
        #expect(try note("1", on: "github-runner-ubuntu-24.04")?.contains("Ubuntu usually") == true)
    }

    @Test @MainActor func advisesOnUserNameInPassword() throws {
        #expect(try note("Sam-12345", on: "debian-13")?.contains("user name") == true)
    }

    @Test @MainActor func waitsForConfirmation() throws {
        #expect(try note("1", on: "debian-13", confirm: "") == nil)
    }
}
