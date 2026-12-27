# Swift on Linux plus OpenSSH, for running every test (including the
# end-to-end tests against a real sshd) in a throwaway container.
FROM swift:6.0-noble@sha256:2534616661192dcd95b129fa6f6a2b776ec1b3f38e31ef758f20f5b986d4f222
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server openssh-client procps curl >/dev/null \
 && mkdir -p /run/sshd \
 && rm -rf /var/lib/apt/lists/*
