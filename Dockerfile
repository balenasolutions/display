# Debian 13.8 (trixie) slim, pinned by multi-arch index digest so builds use
# the exact base that was scanned. Bump tag and digest together:
#   docker buildx imagetools inspect debian:<tag>
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

# Prevent interactive prompts
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
    dbus \
    gettext-base \
    libgl1-mesa-dri=25.* \
    libinput10 \
    udev \
    weston=14.* \
    && rm -rf /var/lib/apt/lists/*

# Setup Weston
RUN mkdir -p /etc/weston/templates
COPY weston-templates/ /etc/weston/templates/
COPY weston-env-defaults.sh /etc/weston/weston-env-defaults.sh


COPY entry.sh /usr/bin/entry.sh
RUN chmod +x /usr/bin/entry.sh

CMD ["/usr/bin/entry.sh"]