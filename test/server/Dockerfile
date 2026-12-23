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

# Cloud images ship this drop-in, which turns password login on.
# The setup script must win over it.
RUN printf 'PasswordAuthentication yes\n' > /etc/ssh/sshd_config.d/50-cloud-init.conf \
    && systemctl enable ssh.service rsyslog.service

STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
