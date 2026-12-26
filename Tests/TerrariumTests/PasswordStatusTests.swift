import Testing
@testable import Terrarium

@Suite struct PasswordStatusTests {
    @Test(arguments: [
        ("", "", nil),
        ("abc", "abc", .short),
        ("abc", "xyz", .short),
        ("abcd", "abcd", .weak),
        ("seven77", "seven77", .weak),
        ("Sam-12345", "Sam-12345", .weak),           // contains the user name
        ("eight888", "", .unconfirmed),
        ("eight888", "eig", .unconfirmed),           // still typing
        ("eight888", "eihgt", .different),
        ("seven77", "seven78", .different),
        ("eight888", "eight888", .match),
    ] as [(String, String, NewMachineModel.PasswordStatus?)])
    @MainActor func status(_ password: String, _ confirm: String, _ expected: NewMachineModel.PasswordStatus?) {
        let m = NewMachineModel()
        m.user = "sam"; m.password = password; m.confirmPassword = confirm
        #expect(m.passwordStatus == expected)
        // Weak is only a warning.
        #expect((m.accountProblem == nil) == (password.count >= 4 && password == confirm))
    }
}
