import Foundation
import Testing
@testable import Terrarium

@Suite struct CloudInitTests {
    func config(_ family: CloudImage.Family) -> CloudInit {
        CloudInit(family: family, user: "tester", password: "pw", hostname: "box", instanceID: "iid-1", sshKeys: ["ssh-ed25519 AAAA test"])
    }

    @Test func userDataIsCloudConfig() {
        let y = config(.debian).userData()
        #expect(y.hasPrefix("#cloud-config\n"))
        #expect(y.contains("ssh-ed25519 AAAA test"))
        #expect(!y.contains("pw\n"), "the password must only appear hashed")
        #expect(y.contains("$6$"))
    }

    @Test func adminGroupFollowsTheFamily() {
        #expect(config(.debian).userData().contains("sudo"))
        #expect(config(.redhat).userData().contains("wheel"))
        #expect(config(.suse).userData().contains("wheel"))
        #expect(config(.alpine).userData().contains("wheel"))
    }

    @Test func alpineSpecifics() {
        let y = config(.alpine).userData()
        #expect(y.contains("/bin/ash"))
        #expect(y.contains("packages: [sudo, tzdata]"))
        #expect(!y.contains("x-systemd"), "Alpine has no systemd")
        #expect(config(.alpine).networkConfig() == nil)
    }

    @Test func systemdFamiliesAutomountTheShare() {
        for f: CloudImage.Family in [.debian, .redhat, .suse] {
            #expect(config(f).userData().contains("x-systemd.automount"), "\(f)")
            #expect(config(f).networkConfig()?.contains("dhcp-identifier: mac") == true, "\(f)")
        }
    }

    @Test func archMatchesItsEthernetName() {
        let net = config(.arch).networkConfig()
        #expect(net?.contains(#"name: "eth*""#) == true)
        #expect(config(.debian).networkConfig()?.contains(#"name: "en*""#) == true)
        #expect(config(.arch).userData().contains("x-systemd.automount"))
    }

    @Test func openSUSEAsksForTheUsersOwnPassword() {
        #expect(config(.suse).userData().contains("!targetpw"))
    }

    @Test func metaData() {
        #expect(config(.debian).metaData() == "instance-id: iid-1\nlocal-hostname: box\n")
    }

    @Test(arguments: [("Ubuntu 26.04", "ubuntu-26-04"), ("T-alpine-3.25", "t-alpine-3-25"), ("!!!", "terrarium"),
                      ("web api  2", "web-api-2")])
    func hostnames(name: String, host: String) {
        #expect(CloudInit.hostname(for: name) == host)
    }
}

@Suite struct SHA512CryptTests {
    // Test vectors from Ulrich Drepper's SHA-crypt specification.
    @Test func specificationVector() {
        #expect(SHA512Crypt.hash("Hello world!", salt: "saltstring")
                == "$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1")
    }

    @Test func roundsVector() {
        #expect(SHA512Crypt.hash("Hello world!", salt: "saltstringsaltstring", rounds: 10000)
                == "$6$rounds=10000$saltstringsaltst$OW1/O6BYHV6BcXZu8QVeXbDWra3Oeqh0sbHbbMCVNSnCM/UrjmM0Dp8vOuZeHBy/YTBmSK6H9qs/y3RnOaw5v.")
    }

    @Test func randomSaltsDiffer() {
        #expect(SHA512Crypt.hash("pw") != SHA512Crypt.hash("pw"))
        #expect(SHA512Crypt.hash("pw").hasPrefix("$6$"))
    }
}
