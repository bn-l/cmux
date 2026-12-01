FROM alpine:3.20

RUN apk add --no-cache openssh python3 iproute2 net-tools ncurses zsh

RUN adduser -D -s /bin/sh dev \
    && mkdir -p /home/dev/.ssh /run/sshd /srv/www \
    && chown -R dev:dev /home/dev/.ssh \
    && chmod 700 /home/dev/.ssh \
    && echo "cmux-ssh-forward-ok" > /srv/www/index.html

# `cmux` is the login for the tests that take a host from CMUX_SSH_TEST_HOST: like the
# macOS host they were written against, it has a zsh login shell and a "<user> in <dir>"
# prompt. `chpasswd -e` with `*` unlocks the account for key-only login (adduser -D locks
# it, and sshd refuses locked accounts without PAM).
RUN adduser -D -s /bin/zsh cmux \
    && echo 'cmux:*' | chpasswd -e \
    && mkdir -p /home/cmux/.ssh \
    && chmod 700 /home/cmux/.ssh \
    && printf '%s\n' "PROMPT='%n in %~ '" > /home/cmux/.zshrc \
    && chown -R cmux:cmux /home/cmux

RUN ssh-keygen -A

COPY sshd_config /etc/ssh/sshd_config
COPY run.sh /usr/local/bin/run.sh
COPY ws_echo.py /usr/local/bin/ws_echo.py
RUN chmod +x /usr/local/bin/run.sh

EXPOSE 22

CMD ["/usr/local/bin/run.sh"]
