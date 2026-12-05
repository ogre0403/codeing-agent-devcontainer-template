CODING_AGENT_IMAGE ?= codeing-agent-devcontainer:standalone
INSTALL_PYTHON ?=
INSTALL_SSHD ?=
BAKE_ARGS ?=

DEVCONTAINER_IMAGE ?= devcontainer-cli

.PHONY: build-coding-agent check-dockerfile check-image-size smoke-test build-devcontainer

build-coding-agent:
	DOCKER_BUILDKIT=1 docker buildx bake \
		-f docker-bake.hcl \
		--var CODING_AGENT_IMAGE=$(CODING_AGENT_IMAGE) \
		$(if $(INSTALL_PYTHON),--var INSTALL_PYTHON=$(INSTALL_PYTHON)) \
		$(if $(INSTALL_SSHD),--var INSTALL_SSHD=$(INSTALL_SSHD)) \
		$(BAKE_ARGS) \
		coding-agent

check-dockerfile:
	./scripts/check-pinned-versions.sh
	@set +e; \
	DOCKER_BUILDKIT=1 docker buildx bake \
		-f docker-bake.hcl \
		--check \
		--var CODING_AGENT_IMAGE=$(CODING_AGENT_IMAGE) \
		$(BAKE_ARGS) \
		coding-agent > /tmp/docker-build-check.log 2>&1; \
	status=$$?; \
	cat /tmp/docker-build-check.log; \
	if [ $$status -eq 0 ]; then exit 0; fi; \
	if grep -q "InvalidDefaultArgInFrom" /tmp/docker-build-check.log && ! grep -qE "^ERROR:" /tmp/docker-build-check.log; then \
		echo "check-dockerfile: only expected InvalidDefaultArgInFrom warnings (required args intentionally have no defaults)"; \
		exit 0; \
	fi; \
	exit $$status

check-image-size:
	IMAGE=$(CODING_AGENT_IMAGE) ./scripts/check-image-size.sh

smoke-test:
	IMAGE=$(CODING_AGENT_IMAGE) ./scripts/smoke-test.sh

build-devcontainer:
	docker build \
	-f devcontainer/Dockerfile \
	-t $(DEVCONTAINER_IMAGE) \
	devcontainer
