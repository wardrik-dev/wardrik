# The daemon as an image, and the release tarball install.sh installs, from one
# build on Ubuntu 22.04, for whichever of amd64 and arm64 it is built on.
# Building there, rather than on anything newer, is what lets the tarball run on
# any Linux with glibc 2.35 and OpenSSL 3: Ubuntu 22.04 and later, and Debian 12
# and later.
#
#   docker build -t wardrik .                                        the image
#   docker build --target tarball --output type=local,dest=dist .    the tarball, in dist/
#
#   docker run -d --name wardrik -p 127.0.0.1:4747:4747 -e WARDRIK_PASSWORD=... -e ANTHROPIC_API_KEY=... \
#     -v wardrik-config:/config -v wardrik:/data wardrik
#   docker exec -it wardrik wardrik init
#
# The builder is hexpm/elixir's image of these versions on the Ubuntu below,
# and the image is that same Ubuntu, so the libraries the release was linked
# against are the ones it runs with.
ARG ELIXIR=1.20.2
ARG OTP=28.5.0.5
ARG UBUNTU=jammy-20260627

FROM hexpm/elixir:${ELIXIR}-erlang-${OTP}-ubuntu-${UBUNTU} AS build

# A C compiler for EKV's SQLite NIF, the one NIF the release builds.
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /src
# Wardrik's own packages from Hex, at the versions mix.exs names. The build runs one mix command
# at a time, and Mix's build lock can wait on its own VM in a fresh container, so it is off.
ENV MIX_ENV=prod LANG=C.UTF-8 WARDRIK_HEX=1 MIX_OS_CONCURRENCY_LOCK=0

RUN mix local.hex --force && mix local.rebar --force

# Dependencies first, so a change to the daemon alone reuses their layer.
COPY mix.exs mix.lock ./
COPY config config
RUN mix deps.get --only prod && mix deps.compile

COPY lib lib
COPY priv priv
COPY rel rel
RUN mix release --overwrite

FROM scratch AS tarball
COPY --from=build /src/_build/prod/wardrikd-*.tar.gz /

FROM ubuntu:${UBUNTU} AS image

# What the release links against, beside glibc: OpenSSL for crypto, ncurses for
# the shell, and the C++ runtime for the JIT. tini is PID 1, so epmd and the
# programs MCP servers run are reaped, and a stop reaches the node.
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates libssl3 libncurses6 libstdc++6 tini \
  && rm -rf /var/lib/apt/lists/*

RUN useradd --create-home --uid 1000 --user-group wardrik \
  && install -d -o wardrik -g wardrik -m 755 /config \
  && install -d -o wardrik -g wardrik -m 700 /data /state

COPY --from=build /src/_build/prod/rel/wardrikd /opt/wardrik

# /config is what a person writes: config.yaml, agents/, policies/ and the env
# file, and what wardrik init writes for them. /data is what the daemon keeps:
# the store, unless config.yaml names one elsewhere, the cookie and the vault's
# key. The HTTP API listens on every interface of the container, since only the
# ports it is run with reach it; config.yaml's http.ip still wins.
ENV PATH=/opt/wardrik/bin:$PATH \
    LANG=C.UTF-8 \
    WARDRIK_CONFIG_DIR=/config \
    WARDRIK_DATA_HOME=/data \
    WARDRIK_STATE_DIR=/state \
    WARDRIK_HTTP_IP=0.0.0.0

USER wardrik
WORKDIR /home/wardrik
VOLUME /config /data
EXPOSE 4747

HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --start-interval=2s \
  CMD wardrik status > /dev/null || exit 1

LABEL org.opencontainers.image.title="wardrik" \
      org.opencontainers.image.description="The open-source server for running agents. Install it once, and connect from any app." \
      org.opencontainers.image.licenses="Apache-2.0"

ENTRYPOINT ["tini", "--", "wardrik"]
CMD ["serve"]
