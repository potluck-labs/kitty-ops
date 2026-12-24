# A stand-in for a fresh Ubuntu 24.04 VPS, for tests/server/run.sh.
# It boots systemd, has the stock OpenSSH server, and carries the
# cloud-init SSH drop-in that turns password login on, as provider
# images often do. It has python3, as cloud images do. Unlike the Docker
# base image, a VPS lets package scripts start services, so policy-rc.d
# goes.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        systemd systemd-sysv dbus openssh-server sudo e2fsprogs \
        ca-certificates iproute2 kmod python3 \
    && rm -rf /var/lib/apt/lists/* \
    && printf 'PasswordAuthentication yes\n' \
        > /etc/ssh/sshd_config.d/50-cloud-init.conf \
    && printf 'PermitRootLogin yes\n' >> /etc/ssh/sshd_config \
    && systemctl enable ssh.socket \
    && rm -f /usr/sbin/policy-rc.d

STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
