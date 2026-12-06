#!/usr/bin/env bash
# Konnect の API で konnect-pseudonymizer を登録する例。
# 必要なもの: curl、jq、Konnect の Personal Access Token。
#
# 使い方:
#   export KONNECT_TOKEN=<Personal Access Token>
#   export KONNECT_REGION=us            # us、eu、au、jp など
#   export AI_GATEWAY_ID=<AI Gateway の ID>
#   ./examples/api.sh
set -euo pipefail

: "${KONNECT_TOKEN:?set KONNECT_TOKEN}"
: "${AI_GATEWAY_ID:?set AI_GATEWAY_ID}"
REGION="${KONNECT_REGION:-us}"
BASE="https://${REGION}.api.konghq.com/v1/ai-gateways/${AI_GATEWAY_ID}"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
AUTH=(-H "Authorization: Bearer ${KONNECT_TOKEN}" -H "Content-Type: application/json")

# 1. カスタムポリシー（コード）を登録する。
jq -n --rawfile schema "${DIR}/policy/schema.lua" --rawfile handler "${DIR}/policy/handler.lua" \
  '{name: "konnect-pseudonymizer", display_name: "konnect-pseudonymizer",
    type: "streaming", schema: $schema, handler: $handler}' |
  curl -sS -X POST "${AUTH[@]}" "${BASE}/custom-policies" -d @- | jq '{id, name}'

# 2. ポリシーを、すべての通信に適用する。
#    salt は Vault の参照にする。値そのものを書かない。
jq -n '{name: "konnect-pseudonymizer", display_name: "konnect-pseudonymizer",
        type: "konnect-pseudonymizer", global: true, enabled: true,
        config: {salt: "{vault://env/konnect-pseudo-salt}",
                 consumer: true, client_ip: true, client_ip_replacement: "0.0.0.0",
                 mcp_mode: "pseudonymize", restore_for_log_policies: true}}' |
  curl -sS -X POST "${AUTH[@]}" "${BASE}/policies" -d @- | jq '{id, name, enabled}'

# コードを更新するときは、カスタムポリシーの ID に PUT する（PATCH は使えない）。
#   curl -X PUT "${BASE}/custom-policies/<id>" -d '{name, display_name, type, schema, handler}'
