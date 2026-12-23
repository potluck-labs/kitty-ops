# A throwaway Ubuntu 24.04 "server" for testing server/setup.sh.
# It runs systemd as PID 1 and looks like a fresh cloud image in the ways
# that matter to the script. Test tools (sshpass, ssh client) are extra.
FROM ubuntu:24.04

ENV container=docker
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        systemd systemd-sysv dbus ca-certificates sudo iproute2 kmod \
        openssh-server rsyslog \
        openssh-client sshpass netcat-openbsd \
    && rm -rf /var/lib/apt/lists/*

# The packages setup.sh installs, so a test run downloads none of them.
# Cloud images ship most of these anyway. Docker's apt key and source are
# removed again, so setup.sh still downloads, checks and writes them.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        curl gnupg ufw unattended-upgrades cryptsetup-bin \
    && install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && echo "deb [signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable" \
        > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin \
    && rm -f /etc/apt/sources.list.d/docker.list /etc/apt/keyrings/docker.asc \
    && rm -rf /var/lib/apt/lists/*

# Cloud images ship this drop-in, which turns password login on.
# The setup script must win over it.
RUN printf 'PasswordAuthentication yes\n' > /etc/ssh/sshd_config.d/50-cloud-init.conf \
    && systemctl enable ssh.service rsyslog.service

STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
