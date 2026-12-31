import XCTest
import Foundation
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Holds a TCP port on 127.0.0.1 so validation sees it as taken.
final class ControlLikeListener {
    let fd: Int32
    let port: Int
    init() throws {
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        self.fd = fd
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 1)
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = Int(UInt16(bigEndian: out.sin_port))
    }
    func close() { _ = Glibc_or_Darwin_close(fd) }
}

@inline(__always) func Glibc_or_Darwin_close(_ fd: Int32) -> Int32 {
    #if canImport(Glibc)
    return Glibc.close(fd)
    #else
    return Darwin.close(fd)
    #endif
}

/// A stand-in for /usr/bin/ssh. Each run appends "pid args" to `calls` and
/// behaves as the first line of `mode` says:
///   ok          logs in, then holds the tunnel open until killed
///   drop        logs in, then the connection drops after 0.3 s
///   refuse      the server refuses the key
///   hostkey     the server's host key changed
///   unreachable the connection is refused before any login
///   test        exits 0 (a successful `ssh … true`)
///   relay       logs in, prints a share address on stdout as
///               localhost.run does, then holds on until its input closes
final class FakeSSH {
    let dir: URL
    var path: String { dir.appendingPathComponent("ssh").path }

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("fakessh-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = """
        #!/bin/bash
        d='\(dir.path)'
        echo "$$ $*" >> "$d/calls"
        mode=$(head -n1 "$d/mode" 2>/dev/null || echo ok)
        host="${@: -1}"
        [ ! -f "$d/mode-$host" ] || mode=$(head -n1 "$d/mode-$host")
        case "$mode" in
          ok) echo "Authenticated to $host ([127.0.0.1]:22) using \\"publickey\\"." >&2; exec sleep 1000 ;;
          drop) echo "Authenticated to $host ([127.0.0.1]:22) using \\"publickey\\"." >&2; sleep 0.3; echo "Connection to $host closed by remote host." >&2; exit 255 ;;
          refuse) echo "me@$host: Permission denied (publickey)." >&2; exit 255 ;;
          hostkey) echo "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @" >&2; echo "Host key verification failed." >&2; exit 255 ;;
          unreachable) echo "ssh: connect to host $host port 22: Connection refused" >&2; exit 255 ;;
          test) exit 0 ;;
          pw*)
            # Asks for the password as ssh does, and has it compared.
            echo "$(env | grep -c secret-word) $(env | grep ^SSH_ASKPASS_REQUIRE)" >> "$d/environments"
            [ "$mode" != pwbefore ] || { echo "Connection closed by $host port 22" >&2; exit 255; }
            [ "$mode" != pwnone ] || { echo "ops@$host: Permission denied (publickey)." >&2; exit 255; }
            p=$("$SSH_ASKPASS" "ops@$host's password: ")
            [ "$mode" != pwclosed ] || { echo "Connection closed by $host port 22" >&2; exit 255; }
            [ "$mode" != pwhang ] || exec sleep 1000
            [ "$mode" != pwmore ] || { echo "Authenticated using \"password\" with partial success." >&2; echo "ops@$host: Permission denied (keyboard-interactive)." >&2; exit 255; }
            [ "$p" = "secret-word" ] || { echo "ops@$host: Permission denied (publickey,password)." >&2; exit 255; }
            echo "Authenticated to $host ([10.0.0.9]:22) using \"password\"." >&2
            [ "$mode" != pwdrop ] || { sleep 0.2; echo "Connection to $host closed by remote host." >&2; exit 255; }
            exec sleep 1000 ;;
          relay)
            echo "Authenticated to $host ([127.0.0.1]:22) using \"publickey\"." >&2
            echo "Connect to http://localhost:3000 or https://admin.localhost.run/ for an account"
            echo "4f2a9c.lhr.life tunneled with tls termination, https://4f2a9c.lhr.life"
            cat > /dev/null; exit 0 ;;
          relaymoves)
            # The relay takes the address away and gives another, twice, and
            # says the last one again.
            echo "Authenticated to $host ([127.0.0.1]:22) using \"publickey\"." >&2
            for a in aa1 bb2 cc3 cc3; do echo "$a.lhr.life tunneled with tls termination, https://$a.lhr.life"; done
            cat > /dev/null; exit 0 ;;
          run)
            # Runs the remote command here, with fake ss and docker from
            # "$d/bin" first in PATH (see ServerPortsTests).
            echo "Authenticated to localhost ([127.0.0.1]:22) using \"publickey\"." >&2
            PATH="$d/bin:$PATH" exec bash -c "${@: -1}" ;;
          echo)
            # Logs in, then answers on the -L port: each line comes back
            # with "echo: " in front, like a service behind the tunnel.
            port=$(echo "$*" | sed -n 's/.*-L \\([0-9]*\\):.*/\\1/p')
            echo "Authenticated to $host ([127.0.0.1]:22) using \\"publickey\\"." >&2
            exec perl -MIO::Socket::INET -e '
              my $s = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => $ARGV[0], Listen => 5, ReuseAddr => 1) or die;
              while (my $c = $s->accept) { if (fork() == 0) { while (my $l = <$c>) { print $c "echo: $l" } exit 0 } close $c }
            ' "$port" ;;
        esac
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
        setMode("ok")
    }

    func setMode(_ m: String) {
        try! (m + "\n").write(to: dir.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    }

    /// For one address only.
    func setMode(_ m: String, for host: String) {
        try! (m + "\n").write(to: dir.appendingPathComponent("mode-" + host), atomically: true, encoding: .utf8)
    }

    var calls: [String] {
        ((try? String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    var callPIDs: [Int32] { calls.compactMap { Int32($0.split(separator: " ").first ?? "") } }

    func makeKey() -> String {
        let k = dir.appendingPathComponent("id_test_\(UUID().uuidString.prefix(6))")
        try! "not a real key".write(to: k, atomically: true, encoding: .utf8)
        return k.path
    }

    deinit { try? FileManager.default.removeItem(at: dir) }
}

func isAlive(_ pid: Int32) -> Bool {
    guard pid > 0 else { return false }
    if kill(pid, 0) != 0 { return false }
    // A zombie still answers kill(0); check its state on Linux.
    #if os(Linux)
    if let s = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
       let close = s.lastIndex(of: ")") {
        let state = s[s.index(close, offsetBy: 2)]
        if state == "Z" { return false }
    }
    #endif
    return true
}

extension XCTestCase {
    func waitUntil(_ timeout: TimeInterval = 5, _ what: String = "condition", file: StaticString = #filePath, line: UInt = #line,
                   _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return }
            usleep(20_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }
}
