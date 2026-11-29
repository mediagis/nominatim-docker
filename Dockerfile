ARG NOMINATIM_VERSION=5.3.3
ARG USER_AGENT=mediagis/nominatim-docker:${NOMINATIM_VERSION}

FROM ubuntu:24.04 AS build

ENV DEBIAN_FRONTEND=noninteractive
ENV LANG=C.UTF-8

WORKDIR /app

# Inspired by https://github.com/reproducible-containers/buildkit-cache-dance?tab=readme-ov-file#apt-get-github-actions
RUN  \
    --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    # Keep downloaded APT packages in the docker build cache
    rm -f /etc/apt/apt.conf.d/docker-clean && \
    echo 'Binary::apt::APT::Keep-Downloaded-Packages "true";' >/etc/apt/apt.conf.d/keep-cache && \
    # Do not start daemons after installation.
    echo '#!/bin/sh\nexit 101' > /usr/sbin/policy-rc.d \
    && chmod +x /usr/sbin/policy-rc.d \
    # Install all required packages.
    && apt-get -y update -qq \
    && apt-get -y install \
        locales \
    && locale-gen en_US.UTF-8 \
    && update-locale LANG=en_US.UTF-8 \
    && apt-get -y install \
        -o APT::Install-Recommends="false" \
        -o APT::Install-Suggests="false" \
        osm2pgsql \
        # PyICU, built against the system ICU. The other Python packages come from uv.lock.
        python3-icu \
        # PostgreSQL.
        postgresql-postgis \
        postgresql-postgis-scripts \
        # Misc.
        curl \
        sudo \
        sshpass \
        openssh-client


# Configure postgres.
RUN true \
    && echo "host all all 0.0.0.0/0 md5" >> /etc/postgresql/16/main/pg_hba.conf \
    && echo "listen_addresses='*'" >> /etc/postgresql/16/main/postgresql.conf

ARG NOMINATIM_VERSION
ARG USER_AGENT

# Nominatim install. The Python dependencies and their versions are locked in uv.lock; see
# README.md for how to update them. Every locked package has a wheel for amd64 and arm64, so
# nothing is compiled. uv is only mounted for this step and isn't part of the image.
COPY pyproject.toml uv.lock /tmp/nominatim-deps/
RUN --mount=type=cache,target=/root/.cache/uv,sharing=locked \
    --mount=from=ghcr.io/astral-sh/uv:0.11.26,source=/uv,target=/usr/local/bin/uv \
    set -e; \
    cd /tmp/nominatim-deps; \
    uv export --frozen --no-emit-project --format requirements-txt -o requirements.txt; \
    if ! grep -q "^nominatim-db==${NOMINATIM_VERSION} " requirements.txt; then \
        echo "uv.lock doesn't pin nominatim-db==${NOMINATIM_VERSION}, run 'uv lock'" >&2; \
        exit 1; \
    fi; \
    UV_LINK_MODE=copy uv pip install --system --break-system-packages --require-hashes \
        --no-deps --compile-bytecode -r requirements.txt; \
    rm -rf /tmp/nominatim-deps

# Postgres config overrides to improve import performance (but reduce crash recovery safety)
COPY conf.d/postgres-import.conf /etc/postgresql/16/main/conf.d/postgres-import.conf.disabled
COPY conf.d/postgres-tuning.conf /etc/postgresql/16/main/conf.d/

COPY config.sh /app/config.sh
COPY init.sh /app/init.sh
COPY start.sh /app/start.sh

# Collapse image to single layer.
FROM scratch

COPY --from=build / /

# Please override this
ENV NOMINATIM_PASSWORD=qaIACxO6wMR3
ENV WARMUP_ON_STARTUP=false

ENV PROJECT_DIR=/nominatim

ARG USER_AGENT
ENV USER_AGENT=${USER_AGENT}

WORKDIR /app

EXPOSE 5432
EXPOSE 8080

COPY conf.d/env $PROJECT_DIR/.env

CMD ["/app/start.sh"]
