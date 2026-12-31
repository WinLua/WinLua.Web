# syntax=docker/dockerfile:1.14
FROM ubuntu:24.04

RUN apt-get update \
    && apt-get install -y --no-install-recommends libsqlite3-0 libsodium23 libstdc++6 \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 0700 -o 10001 -g 10001 /var/lib/winlua \
    && install -d -m 0755 /models

COPY --chmod=u=rwX,go=rX runtime/ /opt/winlua/

ENV LD_LIBRARY_PATH=/opt/winlua/lib \
    TORCH_N_MODULES=/opt/winlua/torch \
    WEB_CQUEUES_ROOT=/opt/winlua/cqueues \
    WEB_CQUEUES_BUILD=/opt/winlua/cqueues/native \
    WEB_HTTP_ROOT=/opt/winlua/lua-http \
    WEB_HTTP_ROCKS=/opt/winlua/rocks \
    WEB_GGUF=/models/model.gguf

WORKDIR /opt/winlua/web
USER 10001:10001
ENTRYPOINT ["/opt/winlua/bin/thlua", "bootstrap.lua", "examples/remote/server.lua"]
CMD ["/var/lib/winlua/chat.db", "8090"]
