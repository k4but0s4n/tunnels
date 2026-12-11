# Swift on Linux plus OpenSSH, for running every test (including the
# end-to-end tests against a real sshd) in a throwaway container.
FROM swift:6.0-noble
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server openssh-client procps >/dev/null \
 && mkdir -p /run/sshd \
 && rm -rf /var/lib/apt/lists/*
