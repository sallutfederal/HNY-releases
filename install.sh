#!/usr/bin/env bash
set -euo pipefail

# HNY Global Installer for macOS and Linux
# Usage: curl -fsSL https://sallutfederal.github.io/HNY-releases/install.sh | bash

REPO="${HNY_REPO:-sallutfederal/HNY-releases}"
REQUESTED_VERSION="${HNY_VERSION:-latest}"
INSTALL_DIR="${HNY_INSTALL_DIR:-$HOME/.local/bin}"
LOCAL_BINARY="${HNY_LOCAL_BINARY:-}"

detect_os() {
  case "$(uname -s)" in
    Linux*) echo "linux" ;;
    Darwin*) echo "darwin" ;;
    *)
      echo "Erro: sistema operacional nao suportado: $(uname -s)" >&2
      exit 1
      ;;
  esac
}

detect_arch() {
  local os="$1"
  local arch
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64)
      if [ "$os" = "darwin" ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = "1" ]; then
        echo "arm64"
      else
        echo "x64"
      fi
      ;;
    arm64|aarch64)
      echo "arm64"
      ;;
    *)
      echo "Erro: arquitetura nao suportada: $arch" >&2
      exit 1
      ;;
  esac
}

verify_sha256() {
  local file_path="$1"
  local asset_name="$2"
  local checksums_file="$3"

  if [ ! -f "$checksums_file" ]; then
    return 0
  fi

  local expected
  expected="$(awk -v name="$asset_name" '$2 == name || $2 == "*"name { print tolower($1); exit }' "$checksums_file")"
  if [ -z "$expected" ]; then
    return 0
  fi

  local actual=""
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$file_path" | awk '{print tolower($1)}')"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "$file_path" | awk '{print tolower($1)}')"
  else
    return 0
  fi

  if [ "$actual" != "$expected" ]; then
    echo "Erro: SHA-256 invalido para $asset_name (esperado $expected, obtido $actual)." >&2
    exit 1
  fi
}

append_path_if_missing() {
  local dir="$1"
  case ":$PATH:" in
    *":$dir:"*) return 0 ;;
  esac

  local line="export PATH=\"$dir:\$PATH\""
  for rc in "$HOME/.zshrc" "$HOME/.bashrc" "$HOME/.profile"; do
    if [ -f "$rc" ] && grep -Fq "$dir" "$rc"; then
      return 0
    fi
  done

  if [ -n "${ZSH_VERSION:-}" ] || [ "${SHELL:-}" = "/bin/zsh" ]; then
    printf '\n%s\n' "$line" >> "$HOME/.zshrc"
  elif [ -f "$HOME/.bashrc" ]; then
    printf '\n%s\n' "$line" >> "$HOME/.bashrc"
  else
    printf '\n%s\n' "$line" >> "$HOME/.profile"
  fi
}

OS="$(detect_os)"
ARCH="$(detect_arch "$OS")"
ASSET_NAME="hny-${OS}-${ARCH}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
TMP_BIN="$TMP_DIR/$ASSET_NAME"
TMP_CHECKSUMS="$TMP_DIR/checksums.txt"

echo ""
echo "============================================="
echo "  Instalando HNY / AP2 CLI globalmente"
echo "============================================="

if [ -n "$LOCAL_BINARY" ]; then
  if [ ! -f "$LOCAL_BINARY" ]; then
    echo "Erro: binario local nao encontrado: $LOCAL_BINARY" >&2
    exit 1
  fi
  echo "-> Usando binario local: $LOCAL_BINARY"
  cp "$LOCAL_BINARY" "$TMP_BIN"
else
  if [ "$REQUESTED_VERSION" = "latest" ]; then
    echo "-> Consultando ultima release em $REPO..."
    TAG=""
    if [ "$REPO" = "sallutfederal/HNY-releases" ]; then
      MANIFEST_JSON="$(curl -fsSL -H "User-Agent: HNY-Installer" -H "Cache-Control: no-cache" "https://sallutfederal.github.io/HNY-releases/latest.json" 2>/dev/null || true)"
      if [ -n "$MANIFEST_JSON" ]; then
        TAG="$(printf '%s' "$MANIFEST_JSON" | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
      fi
    fi
    if [ -z "$TAG" ]; then
      RESOLVED_URL="$(curl -fsSL -o /dev/null -w '%{url_effective}' -H "User-Agent: HNY-Installer" "https://github.com/$REPO/releases/latest" 2>/dev/null || true)"
      case "$RESOLVED_URL" in
        */releases/tag/*) TAG="${RESOLVED_URL##*/releases/tag/}" ;;
      esac
    fi
    if [ -z "$TAG" ]; then
      RELEASE_JSON="$(curl -fsSL -H "User-Agent: HNY-Installer" "https://api.github.com/repos/$REPO/releases/latest")" || {
        echo "Erro: nenhuma release publicada encontrada em https://github.com/$REPO/releases." >&2
        exit 1
      }
      TAG="$(printf '%s' "$RELEASE_JSON" | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    fi
  else
    TAG="$REQUESTED_VERSION"
    case "$TAG" in
      hny-v*) ;;
      *) TAG="hny-v$TAG" ;;
    esac
  fi

  if [ -z "${TAG:-}" ]; then
    echo "Erro: nao foi possivel determinar a tag da release." >&2
    exit 1
  fi

  ASSET_URL="https://github.com/$REPO/releases/download/$TAG/$ASSET_NAME"
  CHECKSUMS_URL="https://github.com/$REPO/releases/download/$TAG/checksums.txt"

  echo "-> Baixando $ASSET_NAME ($TAG)..."
  curl -fsSL -H "User-Agent: HNY-Installer" "$ASSET_URL" -o "$TMP_BIN"

  if curl -fsSL -H "User-Agent: HNY-Installer" "$CHECKSUMS_URL" -o "$TMP_CHECKSUMS" 2>/dev/null; then
    verify_sha256 "$TMP_BIN" "$ASSET_NAME" "$TMP_CHECKSUMS"
  fi
fi

mkdir -p "$INSTALL_DIR"
install -m 0755 "$TMP_BIN" "$INSTALL_DIR/hny"

append_path_if_missing "$INSTALL_DIR"

VERSION="$("$INSTALL_DIR/hny" --version)"
echo ""
echo "  [OK] HNY v$VERSION instalado em $INSTALL_DIR"
echo "  Comando global: hny"
echo "  Execute no terminal: hny"
echo ""
