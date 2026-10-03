# Disposable SSH target for test.sh. Deliberately minimal: only what Ansible
# needs to connect (sshd, sudo, python3), with no apt package lists left in
# the image, so the playbook has to cope with a genuinely fresh host.
ARG BASE_IMAGE=ubuntu:24.04
FROM ${BASE_IMAGE}

ARG TEST_USER=devtest

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends openssh-server sudo python3 \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Passwordless sudo user, reachable with the throwaway key test.sh generated.
RUN useradd --create-home --shell /bin/bash "${TEST_USER}" \
    && echo "${TEST_USER} ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/${TEST_USER}" \
    && chmod 0440 "/etc/sudoers.d/${TEST_USER}" \
    && install -d -m 0700 -o "${TEST_USER}" -g "${TEST_USER}" "/home/${TEST_USER}/.ssh"
# (No COPY --chmod: it needs BuildKit, and the legacy builder must work too.)
COPY authorized_keys /home/${TEST_USER}/.ssh/authorized_keys
RUN chown "${TEST_USER}:${TEST_USER}" "/home/${TEST_USER}/.ssh/authorized_keys" \
    && chmod 0600 "/home/${TEST_USER}/.ssh/authorized_keys"

# Marker test.sh checks over SSH before running the playbook, so a wrong
# inventory can never deploy to the machine running the tests.
RUN mkdir -p /run/sshd \
    && echo "koby-dev-env disposable test container" > /etc/koby-dev-env-test

EXPOSE 22
CMD ["/usr/sbin/sshd", "-D", "-e"]
