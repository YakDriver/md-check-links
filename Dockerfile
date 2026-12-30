# node:26.15.1-alpine3.25, pinned to the multi-arch index digest. Dependabot updates both.
FROM node:26.15.1-alpine3.25@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33

LABEL org.opencontainers.image.title="md-check-links"
LABEL org.opencontainers.image.description="Checks that links in markdown are working"
LABEL org.opencontainers.image.documentation="https://github.com/YakDriver/md-check-links/blob/main/README.md"
LABEL org.opencontainers.image.source="https://github.com/YakDriver/md-check-links"

# The base image already provides node and npm. bash runs the entrypoint, git finds modified files.
RUN apk add --no-cache bash git

WORKDIR /opt/md-check-links
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund \
	&& npm cache clean --force \
	&& node_modules/.bin/markdown-link-check --version

# The entrypoint calls markdown-link-check by name, so its directory has to be on PATH.
ENV PATH="/opt/md-check-links/node_modules/.bin:${PATH}"

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# GitHub Actions sets the working directory to the workspace. For `docker run`, keep `/` as before.
WORKDIR /
ENTRYPOINT ["/entrypoint.sh"]
