# Single source of truth for container image build inputs.
#
# Update versions here, then run `make build-coding-agent`. The Makefile and CI
# both call `docker buildx bake` so they cannot drift from this file.
#
# Image digest pins are multi-arch manifest digests. They were resolved from
# the version tags below; update the tag and digest together.

variable "NODE_BASE" {
  default = "node@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389"
}

variable "RUST_GIT_TOOLS_BASE" {
  default = "rust@sha256:9a7159329166b45f453351a077367f501aa3e98378f7e327530e7966a139d05f"
}

variable "RUST_HERDR_BASE" {
  default = "rust@sha256:31ee7fc65186be7e0e0ccb3f2ca305f14e4739e7642a1ae65753aa5d7b874523"
}

variable "TARGETARCH" {
  default = ""
}

variable "GIT_VERSION" {
  default = "2.56.1"
}

variable "GIT_IGITT_VERSION" {
  default = "0.2.1"
}

variable "GIT_GRAPH_VERSION" {
  default = "0.9.1"
}

variable "LIBGIT2_SYS_VERSION" {
  default = "0.18.8+1.9.7"
}

variable "HERDR_CORE_VERSION" {
  default = "0.1.23"
}

variable "HERDR_CORE_SHA256_LINUX_X86_64" {
  default = "c2779a183d8dae5183e08a3492b7fcb24e95d5da26386428365a884a9c02066d"
}

variable "HERDR_CORE_SHA256_LINUX_AARCH64" {
  default = "7ea2d4a3ed1d5b8b93331f72666aabf6e219dc73c1791a84ab4ff4a6ef93483d"
}

variable "HERDR_OPENSPEC_REF" {
  default = "4e9fbb6f74c37145f46108ac6f758c1a307535ef"
}

variable "HERDR_FILE_VIEWER_REF" {
  default = "d17a068ee753daf5ba205bafd59c130b81b8c6c0"
}

variable "GO_VERSION" {
  default = "1.26.10"
}

variable "LAZYGIT_VERSION" {
  default = "0.55.1"
}

variable "GLOW_VERSION" {
  default = "3.1.0"
}

variable "BAT_VERSION" {
  default = "0.27.0"
}

variable "DELTA_VERSION" {
  default = "0.23.0"
}

variable "NVIM_VERSION" {
  default = "0.12.3"
}

variable "FZF_VERSION" {
  default = "0.73.1"
}

variable "FD_VERSION" {
  default = "10.4.2"
}

variable "NPM_PKG_VER_NEOVIM" {
  default = "5.4.0"
}

variable "NPM_PKG_VER_TREE_SITTER" {
  default = "0.26.9"
}

variable "CLAUDE_CODE_VERSION" {
  default = "2.1.336"
}

variable "OPENSPEC_VERSION" {
  default = "2.3.0"
}

variable "OFFICECLI_VERSION" {
  default = "1.0.163"
}

variable "YARN_VERSION" {
  default = "1.22.22"
}

variable "CHROME_DEVTOOLS_MCP_VERSION" {
  default = "1.15.0"
}

variable "OPENCODE_VERSION" {
  default = "2.4.4"
}

variable "OPENCODE_PLUGIN_COPILOT_USAGE_VERSION" {
  default = "0.7.0"
}

variable "CODEX_RELEASE" {
  default = "0.174.0"
}

variable "RTK_VERSION" {
  default = "v1.3.0"
}

variable "CODEGRAPH_VERSION" {
  default = "v1.6.7"
}

variable "CODEGPT_VERSION" {
  default = "1.8.0"
}

variable "KICKSTART_NVIM_REF" {
  default = "2c341b84485bb2a96913ce6a9ec8bf4c186d9f5e"
}

variable "OPENSTACKCLIENT_REF" {
  default = "400808f8a4d55e55fc324e846a173d745400c465"
}

variable "YQ_VERSION" {
  default = "v4.48.1"
}

variable "JQ_VERSION" {
  default = "1.8.1"
}

variable "GH_VERSION" {
  default = "2.108.0"
}

variable "GLAB_VERSION" {
  default = "1.140.0"
}

variable "AGENT_BROWSER_VERSION" {
  default = "v0.45.1"
}

# Optional feature switches. Defaults preserve the current feature set.
variable "INSTALL_GO" {
  default = "true"
}

variable "INSTALL_PYTHON" {
  default = "true"
}

variable "INSTALL_DOCKER_DAEMON" {
  default = "false"
}

variable "INSTALL_NEOVIM" {
  default = "true"
}

variable "INSTALL_CLAUDE" {
  default = "true"
}

variable "INSTALL_OPENSPEC" {
  default = "true"
}

variable "INSTALL_OFFICECLI" {
  default = "true"
}

variable "INSTALL_YARN" {
  default = "true"
}

variable "INSTALL_CHROME_DEVTOOLS_MCP" {
  default = "true"
}

variable "INSTALL_OPENCODE" {
  default = "true"
}

variable "INSTALL_CODEX" {
  default = "true"
}

variable "INSTALL_HERDR" {
  default = "true"
}

variable "INSTALL_RTK" {
  default = "true"
}

variable "INSTALL_CODEGRAPH" {
  default = "true"
}

variable "INSTALL_CODEGPT" {
  default = "true"
}

variable "INSTALL_GH" {
  default = "true"
}

variable "INSTALL_GLAB" {
  default = "true"
}

variable "INSTALL_AGENT_BROWSER" {
  default = "true"
}

variable "INSTALL_TREESITTER_TOOLCHAIN" {
  default = "false"
}

variable "INSTALL_CHROMIUM" {
  default = "false"
}

# 3.6 GiB, uncompressed, amd64. scripts/check-image-size.sh reads this value.
variable "IMAGE_SIZE_LIMIT_BYTES" {
  default = "3865470566"
}

variable "CODING_AGENT_IMAGE" {
  default = "codeing-agent-devcontainer:standalone"
}

group "default" {
  targets = ["coding-agent"]
}

target "coding-agent" {
  context    = "."
  dockerfile = "agent/Dockerfile"
  tags       = [CODING_AGENT_IMAGE]
  args = {
    NODE_BASE                        = NODE_BASE
    RUST_GIT_TOOLS_BASE              = RUST_GIT_TOOLS_BASE
    RUST_HERDR_BASE                  = RUST_HERDR_BASE
    GIT_VERSION                      = GIT_VERSION
    GIT_IGITT_VERSION                = GIT_IGITT_VERSION
    GIT_GRAPH_VERSION                = GIT_GRAPH_VERSION
    LIBGIT2_SYS_VERSION              = LIBGIT2_SYS_VERSION
    HERDR_CORE_VERSION               = HERDR_CORE_VERSION
    HERDR_CORE_SHA256_LINUX_X86_64   = HERDR_CORE_SHA256_LINUX_X86_64
    HERDR_CORE_SHA256_LINUX_AARCH64  = HERDR_CORE_SHA256_LINUX_AARCH64
    HERDR_OPENSPEC_REF               = HERDR_OPENSPEC_REF
    HERDR_FILE_VIEWER_REF            = HERDR_FILE_VIEWER_REF
    GO_VERSION                       = GO_VERSION
    LAZYGIT_VERSION                  = LAZYGIT_VERSION
    GLOW_VERSION                     = GLOW_VERSION
    BAT_VERSION                      = BAT_VERSION
    DELTA_VERSION                    = DELTA_VERSION
    NVIM_VERSION                     = NVIM_VERSION
    FZF_VERSION                      = FZF_VERSION
    FD_VERSION                       = FD_VERSION
    NPM_PKG_VER_NEOVIM               = NPM_PKG_VER_NEOVIM
    NPM_PKG_VER_TREE_SITTER          = NPM_PKG_VER_TREE_SITTER
    CLAUDE_CODE_VERSION              = CLAUDE_CODE_VERSION
    OPENSPEC_VERSION                 = OPENSPEC_VERSION
    OFFICECLI_VERSION                = OFFICECLI_VERSION
    YARN_VERSION                     = YARN_VERSION
    CHROME_DEVTOOLS_MCP_VERSION      = CHROME_DEVTOOLS_MCP_VERSION
    OPENCODE_VERSION                 = OPENCODE_VERSION
    OPENCODE_PLUGIN_COPILOT_USAGE_VERSION = OPENCODE_PLUGIN_COPILOT_USAGE_VERSION
    CODEX_RELEASE                    = CODEX_RELEASE
    RTK_VERSION                      = RTK_VERSION
    CODEGRAPH_VERSION                = CODEGRAPH_VERSION
    CODEGPT_VERSION                  = CODEGPT_VERSION
    KICKSTART_NVIM_REF               = KICKSTART_NVIM_REF
    OPENSTACKCLIENT_REF              = OPENSTACKCLIENT_REF
    YQ_VERSION                       = YQ_VERSION
    JQ_VERSION                       = JQ_VERSION
    GH_VERSION                       = GH_VERSION
    GLAB_VERSION                     = GLAB_VERSION
    AGENT_BROWSER_VERSION            = AGENT_BROWSER_VERSION
    INSTALL_GO                       = INSTALL_GO
    INSTALL_PYTHON                   = INSTALL_PYTHON
    INSTALL_DOCKER_DAEMON            = INSTALL_DOCKER_DAEMON
    INSTALL_NEOVIM                   = INSTALL_NEOVIM
    INSTALL_CLAUDE                   = INSTALL_CLAUDE
    INSTALL_OPENSPEC                 = INSTALL_OPENSPEC
    INSTALL_OFFICECLI                = INSTALL_OFFICECLI
    INSTALL_YARN                     = INSTALL_YARN
    INSTALL_CHROME_DEVTOOLS_MCP      = INSTALL_CHROME_DEVTOOLS_MCP
    INSTALL_OPENCODE                 = INSTALL_OPENCODE
    INSTALL_CODEX                    = INSTALL_CODEX
    INSTALL_HERDR                    = INSTALL_HERDR
    INSTALL_RTK                      = INSTALL_RTK
    INSTALL_CODEGRAPH                = INSTALL_CODEGRAPH
    INSTALL_CODEGPT                  = INSTALL_CODEGPT
    INSTALL_GH                       = INSTALL_GH
    INSTALL_GLAB                     = INSTALL_GLAB
    INSTALL_AGENT_BROWSER            = INSTALL_AGENT_BROWSER
    INSTALL_TREESITTER_TOOLCHAIN     = INSTALL_TREESITTER_TOOLCHAIN
    INSTALL_CHROMIUM                 = INSTALL_CHROMIUM
  }
}
