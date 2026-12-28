import XCTest
@testable import TunnelsCore

/// Made-up secrets in the ways that terminals, files and logs show them. Each
/// has "Zq7mR2x9" in it, and nothing of that may be left.
final class SecretFilterTests: XCTestCase {
    private let long = "Zq7mR2x9pLk3Vn8Bt5Yw1Hd6Gs4Jf0Qa2Xc7Mz9"

    private func gone(_ list: [String], file: StaticString = #filePath, line: UInt = #line) {
        for s in list {
            let f = SecretFilter(s)
            XCTAssertFalse(f.text.contains("Zq7mR2x9"), "\(s) => \(f.text)", file: file, line: line)
            XCTAssertGreaterThan(f.count, 0, s, file: file, line: line)
            XCTAssertEqual(SecretFilter(f.text).text, f.text, "a second time changes nothing", file: file, line: line)
        }
    }

    func testNamesAndTheirValues() {
        gone(["password=Zq7mR2x9pL", "MYSQL_ROOT_PASSWORD=Zq7mR2x9pL", "export DB_PASS=Zq7mR2x9pL", "LITELLM_MASTER_KEY=Zq7mR2x9pL", "AWS_SECRET_ACCESS_KEY=\(long)", "LITELLM_SALT_KEY=Zq7mR2x9pL",
              "DB_PASSWORD=a&b;c Zq7mR2x9pL", "DB_PASSWORD='two words Zq7mR2x9pL'", "Environment=\"API_TOKEN=Zq7mR2x9pL\"", "- API_TOKEN=Zq7mR2x9pL", "password = Zq7mR2x9pL", "secret_key := \"Zq7mR2x9pL\"",
              #"{"password": "Zq7mR2x9pL"}"#, #""POSTGRES_PASSWORD=Zq7mR2x9pL","#, #""POSTGRES_PASSWORD=with words Zq7mR2x9pL","#, #""apiKey": "Zq7mR2x9pL""#, #"{"a":1,"client_secret":"Zq7mR2x9pL","b":2}"#, #""token": Zq7mR2x9pL"#, #""password": "a\"Zq7mR2x9pL""#,
              "  db_password: Zq7mR2x9pL", "password: \"Zq7mR2x9pL with words\"", "passphrase: correct horse Zq7mR2x9pL", "  tls.key: \(long)", "psk=Zq7mR2x9pL", "requirepass Zq7mR2x9pL1!".replacingOccurrences(of: "requirepass ", with: "requirepass: "),
              "connect(user=ops,password=Zq7mR2x9pL)", "host=db;Pwd=Zq7mR2x9pL;x=1", "2026-12-28 09:11 INFO connecting user=ops password=Zq7mR2x9pL host=db", "https://h/x?token=Zq7mR2x9pL&b=2", "https://h/x?sig=\(long)"])
        XCTAssertEqual(SecretFilter("https://h/x?token=Zq7mR2x9pL&page=2").text, "https://h/x?token=…&page=2")
        XCTAssertEqual(SecretFilter(#"{"password": "Zq7mR2x9pL", "port": 5432}"#).text, #"{"password": …, "port": 5432}"#)
    }

    func testCommands() {
        gone(["echo Zq7mR2x9pL | sudo -S ls", "echo 'bob:Zq7mR2x9pL' | sudo chpasswd", "echo -n \"Zq7mR2x9pL\" | docker login -u bob --password-stdin", "sudo -S ls <<< 'Zq7mR2x9pL'",
              "mysql -u root -pZq7mR2x9pL shop", "redis-cli -a Zq7mR2x9pL ping", "PGPASSWORD=Zq7mR2x9pL psql -h db", "ops@web-1:~$ PGPASSWORD=Zq7mR2x9pL psql -h db", "docker login -u bob -p Zq7mR2x9pL", "docker run -e API_TOKEN=Zq7mR2x9pL x",
              "tool --password Zq7mR2x9pL", "tool --api-key=Zq7mR2x9pL", "curl -H 'x-api-key: Zq7mR2x9pL' https://h", "curl -u bob:Zq7mR2x9pL https://h", "sshpass -p Zq7mR2x9pL ssh box", "htpasswd -b /etc/x bob Zq7mR2x9pL",
              "ALTER USER bob WITH PASSWORD 'Zq7mR2x9pL';", "CREATE USER 'a'@'%' IDENTIFIED BY 'Zq7mR2x9pL';", "SET PASSWORD FOR 'a' = PASSWORD('Zq7mR2x9pL');"])
    }

    func testTokensHashesAndKeys() {
        gone(["Authorization: Basic Zq7mR2x9pLk3Vn8Bt5Yw==", "Authorization: Bearer Zq7mR2x9pLk3", "Set-Cookie: session=Zq7mR2x9pLk3; Path=/", "postgres://u:Zq7mR2x9pL@db/x", "redis://:Zq7mR2x9pL@cache:6379",
              "xoxb-Zq7mR2x9pLk3Vn8", "glpat-Zq7mR2x9pLk3Vn8", "hf_Zq7mR2x9pLk3Vn8Bt5Yw", "sk_live_Zq7mR2x9pLk3Vn8", "sk-proj-Zq7mR2x9pLk3Vn8", long + "=", "key \(long) added",
              "bob:$6$Zq7mR2x9$pLk3Vn8Bt5Yw1Hd6Gs4Jf0Qa2Xc7Mz9:19700:0:99999:7:::", "bob:$2y$05$\(long)", "machine h login bob password Zq7mR2x9pL", "db:5432:app:bob:Zq7mR2x9pL",
              "\(long)\(long)\n\(long)\n-----END OPENSSH PRIVATE KEY-----", "-----BEGIN PRIVATE KEY-----\n\(long)", "-----BEGIN RSA PRIVATE KEY-----\n\(long)\n-----END RSA PRIVATE KEY-----\nafter"])
        XCTAssertTrue(SecretFilter("-----BEGIN RSA PRIVATE KEY-----\n\(long)\n-----END RSA PRIVATE KEY-----\nafter").text.hasSuffix("\nafter"))
    }

    func testWhatFollowsAQuestionForAPassword() {
        gone(["Password: Zq7mR2x9pL", "[sudo] password for ops: Zq7mR2x9pL", "Enter passphrase for key '/x/y': Zq7mR2x9pL", "Root Token: Zq7mR2x9pL", "A random password was generated: Zq7mR2x9pL", "Your code is Zq7mR2x9pL", "The admin password is \"Zq7mR2x9pL\"."])
        gone(["ops@web-1:~$ Zq7mR2x9pL!", "ops@web-1:~$ Zq7mR2x9pL\nZq7mR2x9pL: command not found", "zsh: command not found: Zq7mR2x9pL", "-bash: Zq7mR2x9pL: command not found"])
        XCTAssertFalse(SecretFilter("Your verification code is 482913").text.contains("482913"))
    }

    /// A plain word is only found by what printed it.
    func testTheOutputOfACommandThatShowsSecretsIsLeftOut() {
        let s = "ops@web-1:~$ cat .env\nGREETING=sunflower\nx\nops@web-1:~$ uptime\n up 3 days\nroot@web-1:/etc# grep bob /etc/shadow\nsunflower\nops@web-1:~$ "
        let f = SecretFilter(s, prompt: "ops@web-1:~$ ")
        XCTAssertEqual(f.text, "ops@web-1:~$ cat .env\n\(SecretFilter.leftOut)\nops@web-1:~$ uptime\n up 3 days\nroot@web-1:/etc# grep bob /etc/shadow\n\(SecretFilter.leftOut)\nops@web-1:~$ ")
        XCTAssertEqual(f.count, 2)
        XCTAssertEqual(SecretFilter(f.text, prompt: "ops@web-1:~$ ").text, f.text)
        // Any prompt that the session has now.
        XCTAssertFalse(SecretFilter("➜ printenv\nsunflower\n➜ ", prompt: "➜ ").text.contains("sunflower"))
    }

    func testWhichCommandsShowSecrets() {
        for c in ["cat .env", "sudo cat /etc/shadow", "less ~/app/.env.production", "env", "env | sort", "printenv", "printenv DB_PASSWORD", "export", "docker inspect web", "docker container inspect web", "docker compose config", "docker compose -f a.yml config",
                  "docker exec web env", "kubectl get secret db -o yaml", "kubectl config view --raw", "cat ~/.aws/credentials", "cat ~/.ssh/id_ed25519", "cat /etc/ssl/private/site.key", "grep -r x secrets.yaml", "history", "history | tail", "pass show mail",
                  "op read op://a/b", "vault kv get x", "gpg -d x.gpg", "openssl rand -hex 32", "sudo -u ops cat .pgpass", "cat /proc/12/environ", "cd /srv && cat .env", "gh auth token", "wg genkey", "cat /run/secrets/db"] {
            XCTAssertTrue(SecretFilter.showsSecrets(c), c)
        }
        for c in ["ls -la", "ls -la .env", "docker ps", "docker logs --tail 50 litellm-litellm-1", "docker exec web ls", "cat /etc/hosts", "cat id_ed25519.pub", "cat environment.md", "set -e", "export PATH=/x", "env FOO=1 make", "grep -i error app.log", "kubectl get pods", "kubectl get secrets", "systemctl cat nginx", "ps aux", "ps -ef", "aws sts get-caller-identity",
                  "docker inspect -f '{{.State.Status}}' web", "systemctl status nginx", "journalctl -u nginx -n 50", "tail -f /var/log/syslog", "keyctl show", "git log"] {
            XCTAssertFalse(SecretFilter.showsSecrets(c), c)
        }
    }

    func testAPasswordThatTunnelsHas() {
        XCTAssertEqual(SecretFilter("typed sunflower here", known: ["sunflower"]).text, "typed … here")
        XCTAssertEqual(SecretFilter("a cat", known: ["cat", ""]).text, "a cat", "too short to tell")
    }

    func testDoubtsAreLeftToThePerson() {
        let p = "ops@web-1:~$ "
        XCTAssertEqual(SecretFilter(p + "cat notes\nSunflower77!\nbob Autumn2026x\n" + p, prompt: p).doubts(prompt: p), ["Sunflower77!", "Autumn2026x"])
        XCTAssertEqual(SecretFilter("POST /v1/chat 429 0.0s user bob Autumn2026x").doubts(), ["Autumn2026x"])
        XCTAssertEqual(SecretFilter(p + "cat notes\nSunflower77!\n" + p, prompt: p).doubts(fine: ["Sunflower77!"], prompt: p), [])
        for l in ["Ubuntu 24.04", "x86_64-linux-gnu", "2026-12-28 09:11:02", "litellm-litellm-1", "10.0.0.7:4000", "getty@tty1.service enabled", "0B", "nginx 1.27.3-alpine", "OpenSSH_9.6p1", "/srv/App2/Data", "total 48K", "address-1", "Sunflower77! is in a sentence", "Accepted publickey for root from 10.0.0.7 port 50222 ssh2", "root 812 0.0 0.1 15436 9180 ? Ss 08:12 0:00 sshd", "uid=0(root) gid=0(root)", "admin login page v2.14.1 on Node20"] {
            XCTAssertEqual(SecretFilter(l).doubts(), [], l)
        }
    }

    /// What a question is about has to be left.
    func testOrdinaryOutputStays() {
        let list = """
        d0bcceb156b1   docker.litellm.ai/berriai/litellm:1.110.2   "docker/prod_entrypo…"   9 days ago   Up 9 days (healthy)   0.0.0.0:4000->4000/tcp   litellm-litellm-1
        Dec 28 09:11:02 web-1 sshd[812]: Failed password for root from address-1 port 51234 ssh2
        Permission denied (publickey,password).
        ERROR 1045 (28000): Access denied for user 'app'@'localhost' (using password: YES)
        usage: prompt_tokens=5120 completion_tokens: 88 max_tokens: 4096 "total_tokens": 5208
        PWD=/home/ops
        OLDPWD=/srv/app
        kubernetes-dashboard-7d8f6b5c9d-x2x4z   1/1   Running
        commit 3edc67dc21f21752ca778728d5958e958af21dd9
        sha256:2534616661192dcd95b129fa6f6a2b776ec1b3f38e31ef758f20f5b986d4f222
        c9a646d3-9c61-4cb7-bfcd-ee2522c8f633
        /usr/lib/x86_64-linux-gnu/libcrypto.so.3 => not found
        python3: command not found
        docker-compose: command not found
        Command 'tunnels' not found, did you mean:
        openssl.cnf.d-Makefile.in AbstractSingletonProxyFactoryBean
        nginx: configuration file /etc/nginx/nginx.conf test is successful
        primary_key: id   sort_key=created_at   Status: active
        open /srv/app/config.yaml: no such file or directory
        ssh -p 2222 box
        mkdir -p /srv/a
        root:x:0:0:root:/root:/bin/bash
        password: ${DB_PASSWORD}
        invalid token: unexpected end of file
        """
        for l in list.components(separatedBy: "\n") { XCTAssertEqual(SecretFilter(l).text, l) }
        XCTAssertEqual(SecretFilter(list).count, 0)
    }

    func testItIsQuickEnoughForALongSession() {
        let s = (0..<800).map { "ops@web-1:~$ line \($0) of a log with user=ops and \(UUID().uuidString) in it, password=Zq7mR2x9pL" }.joined(separator: "\n"), start = Date()
        XCTAssertFalse(SecretFilter(s, prompt: "ops@web-1:~$ ").text.contains("Zq7"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
