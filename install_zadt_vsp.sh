#!/bin/zsh
# ============================================================================
# install_zadt_vsp.sh — Deploy ZADT_VSP WebSocket handler to SAP system
# ============================================================================
#
# Usage:
#   ./install_zadt_vsp.sh -s <system>
#   ./install_zadt_vsp.sh -s cu4
#
# Prerequisites:
#   - vsp binary installed (/usr/local/bin/sap/vsp)
#   - System profile configured in ~/.vsp.json
#   - Password available via VSP_<SYSTEM>_PASSWORD env var or Keychain
#   - Package $ZADT_VSP will be created automatically if needed
#
#
# This script deploys using 'vsp deploy' which handles create + activate.
# The 'vsp install zadt-vsp' command has known bugs on some systems,
# so this manual deployment is the reliable alternative.
#
# After deployment, two manual SAP GUI steps are required:
#   1. SAPC: Create APC application ZADT_VSP
#   2. SICF: Activate /sap/bc/apc/sap/zadt_vsp
#
# ============================================================================

set -e

# Parse arguments
SYSTEM=""
while [[ $# -gt 0 ]]; do
  case $1 in
    -s|--system) SYSTEM="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 -s <system>"
      echo ""
      echo "  -s, --system    System name from ~/.vsp.json (e.g., cu4)"
      echo ""
      echo "Prerequisites:"
      echo "  - Set password: export VSP_<SYSTEM>_PASSWORD=..."
      echo "  - Or use Keychain: export VSP_<SYSTEM>_PASSWORD=\$(security find-generic-password -a <USER> -s vsp-sap -w)"
      exit 0
      ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$SYSTEM" ]]; then
  echo "❌ System name required. Usage: $0 -s <system>"
  exit 1
fi

# Resolve script location to find embedded/abap sources
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Look for embedded/abap relative to script location or repo root
if [[ -d "$SCRIPT_DIR/embedded/abap" ]]; then
  ABAP_DIR="$SCRIPT_DIR/embedded/abap"
elif [[ -d "$SCRIPT_DIR/../embedded/abap" ]]; then
  ABAP_DIR="$SCRIPT_DIR/../embedded/abap"
else
  echo "❌ Cannot find embedded/abap directory."
  echo "   Run this script from the vibing-steampunk repo root."
  exit 1
fi

echo ""
echo "╔══════════════════════════════════════════════════════════════╗"
echo "║          ZADT_VSP Manual Deployment                        ║"
echo "╚══════════════════════════════════════════════════════════════╝"
echo ""
echo "  System:  $SYSTEM"
echo "  Sources: $ABAP_DIR"
echo ""

# Check password is available
PASS_VAR="VSP_$(echo "$SYSTEM" | tr '[:lower:]' '[:upper:]')_PASSWORD"
if [[ -z "${(P)PASS_VAR}" ]]; then
  echo "❌ Password not set. Run:"
  echo "   export $PASS_VAR=\"\$(security find-generic-password -a <USER> -s vsp-sap -w)\""
  exit 1
fi

# Verify connection
echo "━━━ Checking connection ━━━"
if ! vsp -s "$SYSTEM" search "T000" > /dev/null 2>&1; then
  echo "❌ Cannot connect to system '$SYSTEM'. Check ~/.vsp.json and password."
  exit 1
fi
echo "✅ Connection OK"
echo ""

# Track results
DEPLOYED=0
SKIPPED=0
FAILED=0
ERRORS=""

deploy() {
  local step=$1
  local file=$2
  local desc=$3

  printf "  [%s] %-30s " "$step" "$desc"

  if [[ ! -f "$ABAP_DIR/$file" ]]; then
    echo "⊘ FILE NOT FOUND"
    SKIPPED=$((SKIPPED + 1))
    return
  fi

  local output
  output=$(vsp -s "$SYSTEM" deploy "$ABAP_DIR/$file" '$ZADT_VSP' 2>&1)
  local rc=$?

  if [[ $rc -eq 0 ]]; then
    echo "✅"
    DEPLOYED=$((DEPLOYED + 1))
  else
    # Check if it's an "already exists" update scenario
    if echo "$output" | grep -q "Updated\|updated"; then
      echo "✅ (updated)"
      DEPLOYED=$((DEPLOYED + 1))
    else
      echo "❌"
      ERRORS="${ERRORS}\n  $desc: $(echo "$output" | grep -i "error\|syntax" | head -3)"
      FAILED=$((FAILED + 1))
    fi
  fi
}

deploy_stub() {
  local step=$1
  local desc=$2

  printf "  [%s] %-30s " "$step" "$desc"

  local stub_file=$(mktemp /tmp/zcl_vsp_git_service.XXXXXX.clas.abap)
  cat > "$stub_file" << 'STUBEOF'
CLASS zcl_vsp_git_service DEFINITION PUBLIC.
  PUBLIC SECTION.
    INTERFACES zif_vsp_service.
  PROTECTED SECTION.
  PRIVATE SECTION.
ENDCLASS.

CLASS zcl_vsp_git_service IMPLEMENTATION.
  METHOD zif_vsp_service~get_domain.
    rv_domain = 'git'.
  ENDMETHOD.

  METHOD zif_vsp_service~handle_message.
    rs_response = VALUE #(
      id      = is_message-id
      success = abap_false
      data    = '{"error":"abapGit not available as individual objects"}'
    ).
  ENDMETHOD.

  METHOD zif_vsp_service~on_disconnect.
  ENDMETHOD.
ENDCLASS.
STUBEOF

  local output
  output=$(vsp -s "$SYSTEM" deploy "$stub_file" '$ZADT_VSP' 2>&1)
  local rc=$?
  rm -f "$stub_file"

  if [[ $rc -eq 0 ]]; then
    echo "✅ (stub)"
    DEPLOYED=$((DEPLOYED + 1))
  else
    echo "❌"
    ERRORS="${ERRORS}\n  $desc: $(echo "$output" | grep -i "error\|syntax" | head -3)"
    FAILED=$((FAILED + 1))
  fi
}

# ── Deploy in dependency order ──────────────────────────────────
echo "━━━ Deploying ABAP objects ━━━"
echo ""

deploy "1/10"  "zif_vsp_service.intf.abap"           "ZIF_VSP_SERVICE"
deploy "2/10"  "zcl_vsp_utils.clas.abap"             "ZCL_VSP_UTILS"
deploy "3/10"  "zadt_cl_tadir_move.clas.abap"         "ZADT_CL_TADIR_MOVE"
deploy "4/10"  "zcl_vsp_rfc_service.clas.abap"        "ZCL_VSP_RFC_SERVICE"
deploy "5/10"  "zcl_vsp_debug_service.clas.abap"      "ZCL_VSP_DEBUG_SERVICE"
deploy "6/10"  "zcl_adt_00_amdp_test.clas.abap"       "ZCL_ADT_00_AMDP_TEST"
deploy "7/10"  "zcl_vsp_amdp_service.clas.abap"       "ZCL_VSP_AMDP_SERVICE"
deploy "8/10"  "zcl_vsp_report_service.clas.abap"     "ZCL_VSP_REPORT_SERVICE"

# Git service: try real file first, fall back to stub
printf "  [9/10]  %-30s " "ZCL_VSP_GIT_SERVICE"
if [[ -f "$ABAP_DIR/zcl_vsp_git_service.clas.abap" ]]; then
  output=$(vsp -s "$SYSTEM" deploy "$ABAP_DIR/zcl_vsp_git_service.clas.abap" '$ZADT_VSP' 2>&1)
  if [[ $? -eq 0 ]]; then
    echo "✅"
    DEPLOYED=$((DEPLOYED + 1))
  else
    echo "⚠️  full version failed, deploying stub..."
    deploy_stub "9/10" "ZCL_VSP_GIT_SERVICE"
  fi
else
  echo "⚠️  source not found, deploying stub..."
  deploy_stub "9/10" "ZCL_VSP_GIT_SERVICE"
fi

deploy "10/10" "zcl_vsp_apc_handler.clas.abap"       "ZCL_VSP_APC_HANDLER"

# ── Summary ─────────────────────────────────────────────────────
echo ""
echo "━━━ Verifying ━━━"
echo ""
vsp -s "$SYSTEM" search "ZCL_VSP*" 2>/dev/null || true
vsp -s "$SYSTEM" search "ZIF_VSP*" 2>/dev/null || true
vsp -s "$SYSTEM" search "ZADT_CL*" 2>/dev/null || true

echo ""
echo "╔══════════════════════════════════════════════════════════════╗"
echo "║  DEPLOYMENT RESULT                                         ║"
echo "╠══════════════════════════════════════════════════════════════╣"
printf "║  Deployed: %-3s  Skipped: %-3s  Failed: %-3s                ║\n" "$DEPLOYED" "$SKIPPED" "$FAILED"
echo "╚══════════════════════════════════════════════════════════════╝"

if [[ $FAILED -gt 0 ]]; then
  echo ""
  echo "❌ Errors:"
  echo -e "$ERRORS"
  echo ""
  echo "Fix the errors and rerun. Objects that succeeded will be"
  echo "updated in place on the next run."
  exit 1
fi

if [[ $DEPLOYED -gt 0 ]]; then
  echo ""
  echo "═══════════════════════════════════════════════════════════════"
  echo "  MANUAL STEPS REQUIRED — Complete in SAP GUI"
  echo "═══════════════════════════════════════════════════════════════"
  echo ""
  echo "  1. CREATE APC APPLICATION (Transaction SAPC)"
  echo "     • Application ID:    ZADT_VSP"
  echo "     • Description:       VSP WebSocket Handler"
  echo "     • Handler Class:     ZCL_VSP_APC_HANDLER"
  echo "     • Connection State:  Stateful"
  echo "     • Save and activate"
  echo ""
  echo "  2. ACTIVATE ICF SERVICE (Transaction SICF)"
  echo "     • Navigate to: /sap/bc/apc/sap/zadt_vsp"
  echo "     • Right-click → Activate Service"
  echo ""
  echo "  3. TEST CONNECTION"
  echo "     vsp -s $SYSTEM call-rfc RFC_PING"
  echo ""
  echo "═══════════════════════════════════════════════════════════════"
fi