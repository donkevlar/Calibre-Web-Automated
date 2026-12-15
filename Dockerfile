# syntax=docker/dockerfile:1

# Simple Example Build Command:
# docker build \
#   --tag ghcr.io/<owner>/calibre-web-automated:unraid-test \
#   --build-arg="BUILD_DATE=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
#   --build-arg="VERSION=unraid-test" .

# ==========================================================================
# STAGE 1: Dependencies - Build Python 3.14 venv, lsof, kepubify & Calibre
# ==========================================================================
ARG CALIBRE_RELEASE=9.1.0
ARG KEPUBIFY_RELEASE=v4.0.4
ARG PYTHON_VERSION=3.14

FROM ghcr.io/linuxserver/baseimage-ubuntu:noble AS dependencies

ARG CALIBRE_RELEASE
ARG KEPUBIFY_RELEASE
ARG PYTHON_VERSION

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

# STEP 1 - Install build-only packages and Python 3.14 from deadsnakes PPA
# Runtime-only libraries (Mesa/X11/ImageMagick/Ghostscript) are intentionally
# omitted from this builder stage to cut build time and intermediate layer size.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
  export DEBIAN_FRONTEND=noninteractive && \
  echo "**** add deadsnakes PPA for Python ${PYTHON_VERSION} ****" && \
  apt-get update && \
  apt-get install -y --no-install-recommends software-properties-common && \
  add-apt-repository -y ppa:deadsnakes/ppa && \
  apt-get update && \
  echo "**** install build packages ****" && \
  apt-get install -y --no-install-recommends \
    build-essential \
    curl \
    libffi-dev \
    libldap2-dev \
    libsasl2-dev \
    libssl-dev \
    libxml2-dev \
    libxslt1-dev \
    python${PYTHON_VERSION} \
    python${PYTHON_VERSION}-dev \
    python${PYTHON_VERSION}-venv \
    xz-utils && \
  # Install lsof 4.99.5 from source to fix hanging issue with 4.95 (issue #654)
  echo "**** install lsof 4.99.5 from source ****" && \
  LSOF_VERSION="4.99.5" && \
  curl -fsSL "https://github.com/lsof-org/lsof/archive/${LSOF_VERSION}.tar.gz" -o /tmp/lsof.tar.gz && \
  tar -xzf /tmp/lsof.tar.gz -C /tmp && \
  cd "/tmp/lsof-${LSOF_VERSION}" && \
  ./Configure -n linux && \
  make -j"$(nproc)" && \
  install -m 755 lsof /usr/bin/lsof && \
  cd / && \
  rm -rf /tmp/lsof* && \
  ln -sf "/usr/bin/python${PYTHON_VERSION}" /usr/bin/python3

# STEP 2 - Set up Python virtual environment
RUN --mount=type=cache,target=/root/.cache/pip \
  python${PYTHON_VERSION} -m venv /lsiopy && \
  /lsiopy/bin/pip install -U pip wheel setuptools

# STEP 3 - Copy requirements files first to maximize Docker layer caching
COPY --chown=abc:abc requirements.txt optional-requirements.txt /app/calibre-web-automated/

RUN --mount=type=cache,target=/root/.cache/pip \
  /lsiopy/bin/pip install -U \
    --find-links https://wheel-index.linuxserver.io/ubuntu/ \
    -r /app/calibre-web-automated/requirements.txt \
    -r /app/calibre-web-automated/optional-requirements.txt

# STEP 4 - Install kepubify
RUN \
  echo "**** install kepubify ****" && \
  if [[ "${KEPUBIFY_RELEASE}" == "newest" ]]; then \
    KEPUBIFY_RELEASE=$(curl -fsSL "https://api.github.com/repos/pgaskin/kepubify/releases/latest" \
      | awk '/tag_name/{print $4;exit}' FS='[""]'); \
  fi && \
  case "$(uname -m)" in \
    x86_64)  KEPUBIFY_ARCH="64bit" ;; \
    aarch64) KEPUBIFY_ARCH="arm64" ;; \
    *)       echo "Unsupported arch: $(uname -m)" >&2; exit 1 ;; \
  esac && \
  curl -fsSL -o /usr/bin/kepubify \
    "https://github.com/pgaskin/kepubify/releases/download/${KEPUBIFY_RELEASE}/kepubify-linux-${KEPUBIFY_ARCH}" && \
  chmod +x /usr/bin/kepubify

# STEP 5 - Install Calibre
RUN \
  mkdir -p /app/calibre && \
  case "$(uname -m)" in \
    x86_64)  CALIBRE_ARCH="x86_64" ;; \
    aarch64) CALIBRE_ARCH="arm64" ;; \
    *)       echo "Unsupported arch: $(uname -m)" >&2; exit 1 ;; \
  esac && \
  curl -fsSL -o /tmp/calibre.txz \
    "https://download.calibre-ebook.com/${CALIBRE_RELEASE}/calibre-${CALIBRE_RELEASE}-${CALIBRE_ARCH}.txz" && \
  tar xf /tmp/calibre.txz -C /app/calibre && \
  rm -f /tmp/calibre.txz

# ============================================================================
# STAGE 2: Final - Lean runtime image (no build toolchain, no duplicate Python)
# ============================================================================
FROM ghcr.io/linuxserver/unrar:latest AS unrar

FROM ghcr.io/linuxserver/baseimage-ubuntu:noble

ARG BUILD_DATE=unknown
ARG VERSION=dev
ARG CALIBRE_RELEASE=9.1.0
ARG KEPUBIFY_RELEASE=v4.0.4
ARG PYTHON_VERSION=3.14

LABEL build_version="Version:- ${VERSION}" \
      build_date="${BUILD_DATE}" \
      maintainer="CrocodileStick" \
      org.opencontainers.image.title="Calibre-Web Automated" \
      org.opencontainers.image.description="Automated eBook library manager built on Calibre-Web (Python ${PYTHON_VERSION}, optimized for Docker/Unraid)" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      net.unraid.docker.webui="http://[IP]:[PORT:8083]/" \
      net.unraid.docker.icon="https://raw.githubusercontent.com/crocodilestick/Calibre-Web-Automated/main/cps/static/favicon.ico"

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

# Install only runtime packages (Python 3.14 installed cleanly once via apt, avoiding duplicate layers)
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
  export DEBIAN_FRONTEND=noninteractive && \
  echo "**** add deadsnakes PPA for Python ${PYTHON_VERSION} runtime ****" && \
  apt-get update && \
  apt-get install -y --no-install-recommends software-properties-common && \
  add-apt-repository -y ppa:deadsnakes/ppa && \
  apt-get update && \
  echo "**** install runtime packages ****" && \
  apt-get install -y --no-install-recommends \
    curl \
    gettext \
    ghostscript \
    imagemagick \
    inotify-tools \
    libasound2t64 \
    libegl1 \
    libgl1 \
    libglx-mesa0 \
    libldap2 \
    libmagic1 \
    libnss3 \
    libopengl0 \
    libsasl2-2 \
    libxcomposite1 \
    libxcursor1 \
    libxdamage1 \
    libxfixes3 \
    libxi6 \
    libxkbcommon0 \
    libxkbfile1 \
    libxrandr2 \
    libxrender1 \
    libxslt1.1 \
    libxtst6 \
    nano \
    python${PYTHON_VERSION} \
    sqlite3 \
    xdg-utils \
    xz-utils \
    zip && \
  ln -sf "/usr/bin/python${PYTHON_VERSION}" /usr/bin/python3 && \
  apt-get -y purge software-properties-common && \
  apt-get -y autoremove && \
  rm -rf \
    /tmp/* \
    /var/lib/apt/lists/* \
    /var/tmp/* \
    /root/.cache

# Copy prebuilt runtime artifacts from dependencies and unrar stages
COPY --from=dependencies /lsiopy /lsiopy
COPY --from=dependencies /usr/bin/kepubify /usr/bin/kepubify
COPY --from=dependencies /app/calibre /app/calibre
COPY --from=dependencies /usr/bin/lsof /usr/bin/lsof
COPY --from=unrar /usr/bin/unrar-ubuntu /usr/bin/unrar

# STEP 6 - Copy application files (changes most frequently -> last for optimal layer caching)
COPY --chown=abc:abc . /app/calibre-web-automated/

# STEP 7 - Configure application, compile translations & bytecode
RUN \
  cp -R /app/calibre-web-automated/root/* / && \
  rm -rf /app/calibre-web-automated/root/ && \
  chmod +x /app/calibre-web-automated/scripts/setup-cwa.sh && \
  /app/calibre-web-automated/scripts/setup-cwa.sh && \
  echo "~~~~ Creating koplugin.zip from KOReader plugin folder... ~~~~" && \
  if [ -d "/app/calibre-web-automated/koreader/plugins/cwasync.koplugin" ]; then \
    cd /app/calibre-web-automated/koreader/plugins && \
    PLUGIN_DIGEST=$(find cwasync.koplugin -type f \( -name "*.lua" -o -name "*.json" \) | sort | xargs sha256sum | sha256sum | cut -d' ' -f1) && \
    echo "Plugin digest: $PLUGIN_DIGEST" && \
    { \
      echo "Plugin files digest: $PLUGIN_DIGEST"; \
      echo "Build date: $(date -u)"; \
      echo "Files included:"; \
      find cwasync.koplugin -type f \( -name "*.lua" -o -name "*.json" \) | sort; \
    } > "cwasync.koplugin/${PLUGIN_DIGEST}.digest" && \
    zip -r koplugin.zip cwasync.koplugin/ && \
    mkdir -p /app/calibre-web-automated/cps/static && \
    cp /app/calibre-web-automated/koreader/plugins/koplugin.zip /app/calibre-web-automated/cps/static/; \
  else \
    echo "Warning: cwasync.koplugin folder not found, skipping zip creation"; \
  fi && \
  # Pre-compile Python bytecode for faster container startup and script execution
  /lsiopy/bin/python3 -m compileall -q /app/calibre-web-automated/cps /app/calibre-web-automated/scripts && \
  chown -R abc:abc /app/calibre-web-automated/cps /app/calibre-web-automated/scripts && \
  echo "${VERSION}" >| /app/CWA_RELEASE && \
  echo "${KEPUBIFY_RELEASE}" >| /app/KEPUBIFY_RELEASE && \
  echo "${CALIBRE_RELEASE}" > /CALIBRE_RELEASE

ENV CALIBRE_CONFIG_DIR=/config/.config/calibre \
    PYTHONUNBUFFERED=1

# Ports and volumes
WORKDIR /config
# The default port CWA listens on. Can be overridden with the CWA_PORT_OVERRIDE environment variable.
EXPOSE 8083
VOLUME /config
VOLUME /cwa-book-ingest
VOLUME /calibre-library

# Health check for container orchestration
# Uses shell form to support environment variable substitution for CWA_PORT_OVERRIDE
# -L follows redirects so the 302 to /login on the root path is treated as healthy.
# curl gets its own time limits so a hung web server fails the check cleanly instead of
# Docker killing curl at --timeout and leaving the connection open (from #1335).
HEALTHCHECK --interval=30s --timeout=3s --start-period=120s --retries=3 \
  CMD curl -fsL --connect-timeout 1 --max-time 2 http://localhost:${CWA_PORT_OVERRIDE:-8083}/ || curl -fsL -k --connect-timeout 1 --max-time 2 https://localhost:${CWA_PORT_OVERRIDE:-8083}/ || exit 1
