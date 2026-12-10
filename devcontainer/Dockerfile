FROM node:20-alpine

ARG YQ_VERSION=v4.48.1
ARG JQ_VERSION=1.8.1
ARG TARGETARCH

# 安裝 Docker CLI, Docker Compose 外掛以及 Git (Dev Container 常用到 git)
RUN apk update && \
    apk add --no-cache docker-cli docker-cli-buildx docker-cli-compose git jq curl ca-certificates

# 安裝 yq (mikefarah) 與 pinned jq binary
RUN case "${TARGETARCH:-$(uname -m)}" in \
        amd64|x86_64) yq_arch=amd64; jq_arch=amd64 ;; \
        arm64|aarch64) yq_arch=arm64; jq_arch=arm64 ;; \
        *) echo "Unsupported architecture: ${TARGETARCH:-$(uname -m)}" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-linux-${jq_arch}" -o /usr/local/bin/jq && \
    chmod 0755 /usr/local/bin/jq && \
    curl -fsSL "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${yq_arch}" -o /usr/local/bin/yq && \
    chmod 0755 /usr/local/bin/yq && \
    jq --version && yq --version

# 全域安裝 Dev Container CLI
RUN npm install -g @devcontainers/cli

# 複製並設定 entrypoint 腳本 (--chmod 讓此層可快取，避免不相關檔案改動就重跑 chmod)
COPY --chmod=0755 entrypoint.sh /entrypoint.sh

# 設定進入點
ENTRYPOINT ["/entrypoint.sh"]