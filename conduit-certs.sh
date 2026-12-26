#!/usr/bin/env bash
# conduit-certs.sh
# Manage TLS certificates for QP Conduit services.
#
# Usage:
#   conduit-certs.sh                    List all certificates
#   conduit-certs.sh --rotate hub       Reissue certificate for hub
#   conduit-certs.sh --inspect hub      Show certificate details
#   conduit-certs.sh --trust            Install CA in system trust store
#
# Copyright 2026 Quantum Pipes Technologies, LLC
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/conduit-preflight.sh"

# ---------------------------------------------------------------------------
# Usage
# ---------------------------------------------------------------------------
usage() {
    local code="${1:-0}"
    cat <<EOF
Usage: conduit-certs.sh [OPTIONS]

Manage TLS certificates for registered services.

Options:
  --rotate NAME         Revoke and reissue certificate for a service
  --inspect NAME        Show detailed certificate information
  --trust               Install the internal CA in the system trust store
  -h, --help            Show this help

With no options, lists all certificates and their expiry dates.
EOF
    exit "$code"
}

# ---------------------------------------------------------------------------
# Parse arguments (supports both --opt=value and --opt value)
# ---------------------------------------------------------------------------
ACTION="list"
TARGET_NAME=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rotate=*) ACTION="rotate"; TARGET_NAME="${1#*=}"; shift ;;
        --rotate) [[ $# -ge 2 ]] || { log_error "--rotate requires a value"; usage 2; }; ACTION="rotate"; TARGET_NAME="$2"; shift 2 ;;
        --inspect=*) ACTION="inspect"; TARGET_NAME="${1#*=}"; shift ;;
        --inspect) [[ $# -ge 2 ]] || { log_error "--inspect requires a value"; usage 2; }; ACTION="inspect"; TARGET_NAME="$2"; shift 2 ;;
        --trust) ACTION="trust"; shift ;;
        --help|-h) usage 0 ;;
        *)
            log_error "Unknown option: $1"
            usage 2
            ;;
    esac
done

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------
case "$ACTION" in
    list)
        echo ""
        echo "=== TLS Certificates ==="
        echo ""
        tls_list_certs
        echo ""
        ;;

    rotate)
        if [[ -z "$TARGET_NAME" ]]; then
            log_error "Service name required for --rotate"
            exit 1
        fi
        validate_service_name "$TARGET_NAME"

        echo ""
        log_info "Rotating certificate for: $TARGET_NAME"

        # Revoke old cert
        tls_revoke_cert "$TARGET_NAME"

        # Issue new cert
        tls_issue_cert "$TARGET_NAME"

        # Regenerate routes and reload
        route_generate_caddyfile
        route_reload 2>/dev/null || log_warn "Caddy not running. Restart to use new certificate."

        audit_log "cert_rotate" "success" \
            "Certificate rotated for service: ${TARGET_NAME}" \
            "{\"name\":\"${TARGET_NAME}\"}"

        log_success "Certificate rotated for '$TARGET_NAME'"
        echo ""
        ;;

    inspect)
        if [[ -z "$TARGET_NAME" ]]; then
            log_error "Service name required for --inspect"
            exit 1
        fi
        validate_service_name "$TARGET_NAME"

        certs_dir="${CONDUIT_CERTS_DIR:-$(ensure_config_dir)/certs}"
        cert_file="${certs_dir}/${TARGET_NAME}/cert.pem"

        if [[ ! -f "$cert_file" ]]; then
            log_error "No certificate found for service '$TARGET_NAME'"
            exit 1
        fi

        echo ""
        echo "=== Certificate: $TARGET_NAME ==="
        echo ""
        openssl x509 -in "$cert_file" -text -noout
        echo ""
        ;;

    trust)
        echo ""
        log_info "Installing internal CA into system trust store..."

        # Capsule-everything: the CA-trust install is the highest-privilege
        # sudo-backed operation in Conduit (it changes what certificates the
        # whole host trusts), so it MUST leave an immutable audit/capsule record
        # whether it succeeds or fails. Mirror the cert_rotate / dns_flush
        # treatment so the privileged surface is consistently sealed.
        os_type="$(uname -s)"
        if tls_trust_ca; then
            audit_log "ca_trust_install" "success" \
                "Internal CA installed into system trust store" \
                "{\"os\":\"${os_type}\"}"
        else
            trust_rc=$?
            audit_log "ca_trust_install" "failure" \
                "Internal CA trust install failed (exit ${trust_rc})" \
                "{\"os\":\"${os_type}\",\"exit_code\":${trust_rc}}"
            echo ""
            exit "$trust_rc"
        fi
        echo ""
        ;;
esac
