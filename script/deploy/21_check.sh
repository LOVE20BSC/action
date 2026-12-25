#!/usr/bin/env bash
set -euo pipefail

# Deployment and initialization check: read-only over config and chain state (forge inspect
# compiles locally and refreshes out/cache, never writes an address file). Loads its own
# check inputs instead of relying on a preloaded environment: network.params provides RPC and
# chain ID and addresses.core.params the expected core bindings
# and addresses.action.params the deployed addresses to verify.
# Usage: script/deploy/21_check.sh <network>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# forge inspect locates foundry.toml through the current directory, unlike cast: without switching
# to the project root the runtime comparison gets an empty artifact and falsely reports "runtime
# unavailable".
cd "$PROJECT_ROOT"

network="${1:?usage: script/deploy/21_check.sh <network>}"
NETWORK_DIR="$PROJECT_ROOT/script/network/$network"

# Parameter file loader: 1e17 / 1_000_000 style literals are expanded to decimal on load (params.sh).
source "$SCRIPT_DIR/params.sh"

if [ ! -d "$NETWORK_DIR" ]; then
    echo "Error: Network directory not found: $NETWORK_DIR"
    exit 1
fi

if [ ! -f "$NETWORK_DIR/addresses.action.params" ]; then
    echo "Error: Missing $NETWORK_DIR/addresses.action.params; run one_click_deploy.sh first"
    exit 1
fi

# Parameters come from files only; inherited values must not override the configuration.
params_unset_all "$NETWORK_DIR/network.params" "$NETWORK_DIR/addresses.core.params" \
    "$NETWORK_DIR/addresses.action.params"

params_load "$NETWORK_DIR/network.params"
if [ -f "$NETWORK_DIR/.account" ]; then
    set -a
    source "$NETWORK_DIR/.account"
    set +a
fi
params_load "$NETWORK_DIR/addresses.core.params"
params_load "$NETWORK_DIR/addresses.action.params"

# The address file's key set must equal the expected contract/library set: a renamed key would leave
# later variables silently empty and fail much later with an unhelpful message, so assert it here.
address_file="$NETWORK_DIR/addresses.action.params"
CONTRACT_ADDRESS_FIELDS="GROUP_ACTION_EXECUTOR_ADDRESS GROUP_MANAGER_ADDRESS GROUP_MEMBER_RELATION_ADDRESS GROUP_JOIN_ADDRESS GROUP_SERVICE_EXECUTOR_ADDRESS LP_EXECUTOR_ADDRESS"
GROUP_ACTION_LIBRARY_SPECS=(
    "GroupActionVerify src/GroupActionVerify.sol GROUP_ACTION_VERIFY_LIBRARY_ADDRESS"
    "GroupActionRewards src/GroupActionRewards.sol GROUP_ACTION_REWARDS_LIBRARY_ADDRESS"
)
GROUP_SERVICE_LIBRARY_SPECS=(
    "GroupServiceMemberRewards src/GroupServiceMemberRewards.sol GROUP_SERVICE_MEMBER_REWARDS_LIBRARY_ADDRESS"
    "GroupServicePartners src/GroupServicePartners.sol GROUP_SERVICE_PARTNERS_LIBRARY_ADDRESS"
)

GROUP_JOIN_LIBRARY_ARGS=(--libraries "src/GroupJoinStorage.sol:GroupJoinStorage:${GROUP_JOIN_STORAGE_LIBRARY_ADDRESS:-}")
GROUP_ACTION_LIBRARY_FIELDS=""
GROUP_ACTION_LIBRARY_ARGS=()
GROUP_SERVICE_LIBRARY_FIELDS=""
GROUP_SERVICE_LIBRARY_ARGS=()
ALL_LIBRARY_NAMES=("GroupJoinStorage")
ALL_LIBRARY_FIELDS=("GROUP_JOIN_STORAGE_LIBRARY_ADDRESS")
for spec in "${GROUP_ACTION_LIBRARY_SPECS[@]}"; do
    read -r lib_name lib_path lib_field <<< "$spec"
    GROUP_ACTION_LIBRARY_FIELDS+=" $lib_field"
    GROUP_ACTION_LIBRARY_ARGS+=(--libraries "$lib_path:$lib_name:${!lib_field:-}")
    ALL_LIBRARY_NAMES+=("$lib_name")
    ALL_LIBRARY_FIELDS+=("$lib_field")
done
for spec in "${GROUP_SERVICE_LIBRARY_SPECS[@]}"; do
    read -r lib_name lib_path lib_field <<< "$spec"
    GROUP_SERVICE_LIBRARY_FIELDS+=" $lib_field"
    GROUP_SERVICE_LIBRARY_ARGS+=(--libraries "$lib_path:$lib_name:${!lib_field:-}")
    ALL_LIBRARY_NAMES+=("$lib_name")
    ALL_LIBRARY_FIELDS+=("$lib_field")
done
GROUP_ACTION_LIBRARY_FIELDS=${GROUP_ACTION_LIBRARY_FIELDS# }
GROUP_SERVICE_LIBRARY_FIELDS=${GROUP_SERVICE_LIBRARY_FIELDS# }
expected_keys="$CONTRACT_ADDRESS_FIELDS GROUP_JOIN_STORAGE_LIBRARY_ADDRESS $GROUP_ACTION_LIBRARY_FIELDS $GROUP_SERVICE_LIBRARY_FIELDS"
actual_keys=$(grep -oE '^[A-Z0-9_]+=' "$address_file" | sed 's/=$//' | sort | tr '\n' ' ' || true)
if [ "$actual_keys" != "$(printf '%s\n' $expected_keys | sort | tr '\n' ' ')" ]; then
    echo "Error: $address_file key set mismatch"
    echo "  expected: $(printf '%s\n' $expected_keys | sort | tr '\n' ' ')"
    echo "  actual:   $actual_keys"
    if [[ " $actual_keys" == *" GROUP_PARTNERS_LIBRARY_ADDRESS "* ]]; then
        printf '  To regenerate this legacy address file, run script/deploy/one_click_deploy.sh %q\n' "$network"
    fi
    exit 1
fi

# Colors.
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
GRAY='\033[0;90m'
NC='\033[0m' # No Color

echo ""
echo -e "${CYAN}╔════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║     Verifying Action Deployment      ║${NC}"
echo -e "${CYAN}╚════════════════════════════════════════╝${NC}"
echo ""

# Every contract and library address must be set and look like a nonzero address: a malformed one
# would surface as "not deployed" and hide the real cause. The predicate matches 31_verify.sh.
for field in $expected_keys; do
    if [[ ! ${!field:-} =~ ^0x[0-9a-fA-F]{40}$ ]] || [[ ${!field:-} = 0x0000000000000000000000000000000000000000 ]]; then
        echo -e "${RED}✗ Error: $field is missing or invalid in $address_file${NC}"
        exit 1
    fi
done

# Helper: normalize output (strip quotes and the scientific-notation marker).
normalize_output() {
    local value="$1"
    # strip surrounding quotes
    value="${value%\"}"
    value="${value#\"}"
    # strip the scientific-notation marker [1e18]
    value="${value% \[*\]}"
    echo "$value"
}

# Helper: verify a single value.
verify_value() {
    local field_name=$1
    local expected=$2
    local actual=$3

    # normalize both values
    expected=$(normalize_output "$expected")
    actual=$(normalize_output "$actual")

    if [[ "$expected" =~ ^0x[0-9a-fA-F]{40}$ && "$actual" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
        expected=$(echo "$expected" | tr '[:upper:]' '[:lower:]')
        actual=$(echo "$actual" | tr '[:upper:]' '[:lower:]')
    fi

    if [ "$expected" = "$actual" ]; then
        echo -e "  ${GREEN}✓${NC} ${field_name}"
        echo -e "    ${GRAY}Expected: ${expected}${NC}"
        echo -e "    ${GRAY}Actual:   ${actual}${NC}"
        return 0
    else
        echo -e "  ${RED}✗${NC} ${field_name}"
        echo -e "    ${GRAY}Expected: ${expected}${NC}"
        echo -e "    ${YELLOW}Actual:   ${actual}${NC}"
        return 1
    fi
}

# Helper: verify that a contract is deployed.
verify_deployed() {
    local name=$1
    local address=$2

    local code
    code=$(cast code "$address" --rpc-url "$RPC_URL" 2>/dev/null) || return 1
    if [[ ! "$code" =~ ^0x[0-9a-fA-F]+$ ]]; then
        echo -e "${RED}✗ $name not deployed at $address${NC}"
        return 1
    fi
    return 0
}

# Checking addresses alone cannot detect a library swap inside one Executor, so compare the fully
# linked runtime code. Executor protocol addresses are fixed as immutables in the constructor: the
# build artifact has zeros in those slots and the chain fills them from the constructor arguments.
# Only deployedBytecode.immutableReferences are backfilled; the artifact's linkReferences also carry
# a start field whose creation-link offset may fall inside the runtime range, so they must not be
# allowed to mask a real difference.
apply_chain_immutables() {
    local contract_name=$1
    local expected=$2
    local actual=$3

    local artifact starts
    artifact=$(forge inspect "$contract_name" artifact 2>/dev/null) || return 1
    starts=$(printf '%s' "$artifact" | python3 -c '
import json
import sys

artifact = json.load(sys.stdin)
references = (artifact.get("deployedBytecode") or {}).get("immutableReferences") or {}
for entries in references.values():
    for entry in entries:
        if entry.get("length") != 32:
            raise SystemExit("immutable slot length is not 32")
        print(entry["start"])
' 2>/dev/null) || return 1

    local offset begin
    while IFS= read -r offset; do
        [ -z "$offset" ] && continue
        begin=$((offset * 2 + 2))
        expected="${expected:0:$begin}${actual:$begin:64}${expected:$((begin + 64))}"
    done <<< "$starts"

    printf '%s' "$expected"
}

verify_runtime_matches_artifact() {
    local contract_name=$1
    local address=$2
    shift 2

    local expected actual
    expected=$(forge inspect "$contract_name" deployedBytecode "$@" 2>/dev/null || true)
    actual=$(cast code "$address" --rpc-url "$RPC_URL" 2>/dev/null || true)
    if [ -z "$expected" ] || [ -z "$actual" ]; then
        echo -e "${RED}✗ $contract_name runtime unavailable at $address${NC}"
        return 1
    fi

    expected=$(printf '%s' "$expected" | tr 'A-F' 'a-f')
    actual=$(printf '%s' "$actual" | tr 'A-F' 'a-f')
    if ! expected=$(apply_chain_immutables "$contract_name" "$expected" "$actual"); then
        echo -e "${RED}✗ $contract_name artifact unavailable${NC}"
        return 1
    fi
    if [ "$expected" != "$actual" ]; then
        echo -e "${RED}✗ $contract_name runtime does not match its build artifact${NC}"
        echo -e "    ${GRAY}${address}${NC}"
        return 1
    fi

    echo -e "  ${GREEN}✓${NC} ${contract_name} runtime matches build artifact"
    echo -e "    ${GRAY}${address}${NC}"
}

# The immutable backfill masks these slots' values, so read every constructor-derived address back.
# Each Executor derives its protocol addresses from trusted deployments. App-specific bindings are
# appended by the caller.
verify_executor_bindings() {
    local name=$1
    local address=$2
    shift 2

    local pair getter expected actual
    for pair in "MINT_ADDRESS:$MINT_ADDRESS" "SUBMIT_ADDRESS:$SUBMIT_ADDRESS" \
        "VOTE_ADDRESS:$VOTE_ADDRESS" "STAKE_ADDRESS:$STAKE_ADDRESS" \
        "MEMBER_NFT_ADDRESS:$MEMBER_NFT_ADDRESS" "PHASE_ADDRESS:$PHASE_ADDRESS" "$@"; do
        getter=${pair%%:*}
        expected=${pair#*:}
        actual=$(cast call "$address" "$getter()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
        verify_value "$name.$getter" "$expected" "$actual" || ((FAILED+=1))
    done
}

verify_address_binding() {
    local name=$1 address=$2 getter=$3 expected=$4 actual
    actual=$(cast call "$address" "$getter()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
    verify_value "$name.$getter" "$expected" "$actual" || ((FAILED+=1))
}

# A library's runtime code embeds its own address at the start (written by the constructor at
# deployment) and the build artifact has twenty zero bytes there. Comparing directly would flag
# every deployed library as mismatched, so substitute that single spot with the recorded address
# first.
verify_library_runtime_matches_artifact() {
    local contract_name=$1
    local address=$2

    local expected actual placeholder self
    expected=$(forge inspect "$contract_name" deployedBytecode 2>/dev/null || true)
    actual=$(cast code "$address" --rpc-url "$RPC_URL" 2>/dev/null || true)
    if [ -z "$expected" ] || [ -z "$actual" ]; then
        echo -e "${RED}✗ $contract_name runtime unavailable at $address${NC}"
        return 1
    fi

    expected=$(printf '%s' "$expected" | tr 'A-F' 'a-f')
    actual=$(printf '%s' "$actual" | tr 'A-F' 'a-f')
    placeholder="73$(printf '%040d' 0)"
    # Replace the first occurrence only: every linked library has exactly one today. A
    # different count means the compiler layout changed, and silently substituting the first would
    # flag correct on-chain code as mismatched, so fail loudly.
    local occurrences
    occurrences=$(printf '%s' "$expected" | grep -o "$placeholder" | wc -l | tr -d ' ' || true)
    if [ "$occurrences" -ne 1 ]; then
        echo -e "${RED}✗ $contract_name self-address placeholder count is $occurrences, expected 1${NC}"
        echo -e "    ${GRAY}library bytecode layout changed; revisit the substitution rule${NC}"
        return 1
    fi
    self=$(printf '%s' "$address" | tr 'A-F' 'a-f')
    expected=${expected/$placeholder/73${self#0x}}

    if [ "$expected" != "$actual" ]; then
        echo -e "${RED}✗ $contract_name runtime does not match its build artifact${NC}"
        echo -e "    ${GRAY}${address}${NC}"
        return 1
    fi

    echo -e "  ${GREEN}✓${NC} ${contract_name} runtime matches build artifact"
    echo -e "    ${GRAY}${address}${NC}"
}

# Helper: print a contract header.
print_contract_header() {
    local num=$1
    local name=$2
    local address=$3
    echo ""
echo -e "${BLUE}[$num/7]${NC} ${CYAN}${name}${NC}"
    echo -e "${GRAY}      ${address}${NC}"
}

FAILED=0

# Skip the runtime comparison when an address has no code: one failure is counted once, so "1
# contract not deployed" does not become two failed checks. The library loop uses the same rule.
verify_deployed_and_runtime() {
    local contract_name=$1
    local address=$2
    shift 2
    if ! verify_deployed "$contract_name" "$address"; then
        FAILED=$((FAILED + 1))
        return
    fi
    verify_runtime_matches_artifact "$contract_name" "$address" "$@" || ((FAILED+=1))
}

ACTUAL_CHAIN_ID=$(cast chain-id --rpc-url "$RPC_URL")
verify_value "CHAIN_ID" "$CHAIN_ID" "$ACTUAL_CHAIN_ID" || exit 1

# 1. Stake and shared Core derivation source.
print_contract_header "1" "Stake (derived bindings)" "$STAKE_ADDRESS"
verify_deployed "Stake" "$STAKE_ADDRESS" || ((FAILED+=1))
ACTUAL_STAKE_MEMBER=$(cast call "$STAKE_ADDRESS" "MEMBER_NFT_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "MEMBER_NFT_ADDRESS" "$MEMBER_NFT_ADDRESS" "$ACTUAL_STAKE_MEMBER" || ((FAILED+=1))
ACTUAL_STAKE_PHASE=$(cast call "$STAKE_ADDRESS" "PHASE_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "PHASE_ADDRESS" "$PHASE_ADDRESS" "$ACTUAL_STAKE_PHASE" || ((FAILED+=1))
ACTUAL_STAKE_VOTE=$(cast call "$STAKE_ADDRESS" "VOTE_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "VOTE_ADDRESS" "$VOTE_ADDRESS" "$ACTUAL_STAKE_VOTE" || ((FAILED+=1))
ACTUAL_STAKE_LAUNCH=$(cast call "$STAKE_ADDRESS" "LAUNCH_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "LAUNCH_ADDRESS" "$LAUNCH_ADDRESS" "$ACTUAL_STAKE_LAUNCH" || ((FAILED+=1))
ACTUAL_VOTE_MINT=$(cast call "$VOTE_ADDRESS" "MINT_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "Vote MINT_ADDRESS" "$MINT_ADDRESS" "$ACTUAL_VOTE_MINT" || ((FAILED+=1))
ACTUAL_LAUNCH_MINT=$(cast call "$LAUNCH_ADDRESS" "MINT_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "Launch MINT_ADDRESS" "$MINT_ADDRESS" "$ACTUAL_LAUNCH_MINT" || ((FAILED+=1))
ACTUAL_STAKE_FACTORY=$(cast call "$STAKE_ADDRESS" "PAIR_FACTORY_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_deployed "Stake PAIR_FACTORY_ADDRESS" "$ACTUAL_STAKE_FACTORY" || ((FAILED+=1))
ACTUAL_LAUNCH_FACTORY=$(cast call "$LAUNCH_ADDRESS" "PAIR_FACTORY_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "Stake/Launch PAIR_FACTORY_ADDRESS" "$ACTUAL_LAUNCH_FACTORY" "$ACTUAL_STAKE_FACTORY" || ((FAILED+=1))
ACTUAL_STAKE_ROUTER=$(cast call "$STAKE_ADDRESS" "ROUTER_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_deployed "Stake ROUTER_ADDRESS" "$ACTUAL_STAKE_ROUTER" || ((FAILED+=1))

# 2. LpExecutor.
print_contract_header "2" "LpExecutor" "$LP_EXECUTOR_ADDRESS"
verify_deployed_and_runtime "LpExecutor" "$LP_EXECUTOR_ADDRESS"

verify_executor_bindings "LpExecutor" "$LP_EXECUTOR_ADDRESS" "PAIR_FACTORY_ADDRESS:$ACTUAL_STAKE_FACTORY"

# 3. GroupManager.
print_contract_header "3" "GroupManager" "$GROUP_MANAGER_ADDRESS"
verify_deployed_and_runtime "GroupManager" "$GROUP_MANAGER_ADDRESS"
verify_address_binding "GroupManager" "$GROUP_MANAGER_ADDRESS" "SUBMIT_ADDRESS" "$SUBMIT_ADDRESS"
verify_address_binding "GroupManager" "$GROUP_MANAGER_ADDRESS" "MEMBER_NFT_ADDRESS" "$MEMBER_NFT_ADDRESS"
verify_address_binding "GroupManager" "$GROUP_MANAGER_ADDRESS" "PHASE_ADDRESS" "$PHASE_ADDRESS"

# 4. GroupMemberRelation.
print_contract_header "4" "GroupMemberRelation" "$GROUP_MEMBER_RELATION_ADDRESS"
verify_deployed_and_runtime "GroupMemberRelation" "$GROUP_MEMBER_RELATION_ADDRESS"
verify_address_binding "GroupMemberRelation" "$GROUP_MEMBER_RELATION_ADDRESS" "GROUP_MANAGER_ADDRESS" "$GROUP_MANAGER_ADDRESS"
verify_address_binding "GroupMemberRelation" "$GROUP_MEMBER_RELATION_ADDRESS" "GROUP_JOIN_ADDRESS" "$GROUP_JOIN_ADDRESS"
verify_address_binding "GroupMemberRelation" "$GROUP_MEMBER_RELATION_ADDRESS" "MEMBER_NFT_ADDRESS" "$MEMBER_NFT_ADDRESS"
verify_address_binding "GroupMemberRelation" "$GROUP_MEMBER_RELATION_ADDRESS" "PHASE_ADDRESS" "$PHASE_ADDRESS"

# 5. GroupJoin.
print_contract_header "5" "GroupJoin" "$GROUP_JOIN_ADDRESS"
verify_deployed_and_runtime "GroupJoin" "$GROUP_JOIN_ADDRESS" "${GROUP_JOIN_LIBRARY_ARGS[@]}"
verify_address_binding "GroupJoin" "$GROUP_JOIN_ADDRESS" "GROUP_MANAGER_ADDRESS" "$GROUP_MANAGER_ADDRESS"
verify_address_binding "GroupJoin" "$GROUP_JOIN_ADDRESS" "GROUP_MEMBER_RELATION_ADDRESS" "$GROUP_MEMBER_RELATION_ADDRESS"
verify_address_binding "GroupJoin" "$GROUP_JOIN_ADDRESS" "MEMBER_NFT_ADDRESS" "$MEMBER_NFT_ADDRESS"
verify_address_binding "GroupJoin" "$GROUP_JOIN_ADDRESS" "PHASE_ADDRESS" "$PHASE_ADDRESS"
verify_address_binding "GroupJoin" "$GROUP_JOIN_ADDRESS" "SUBMIT_ADDRESS" "$SUBMIT_ADDRESS"

# 6. GroupActionExecutor.
print_contract_header "6" "GroupActionExecutor" "$GROUP_ACTION_EXECUTOR_ADDRESS"
verify_deployed_and_runtime "GroupActionExecutor" "$GROUP_ACTION_EXECUTOR_ADDRESS" \
    "${GROUP_ACTION_LIBRARY_ARGS[@]}"

verify_executor_bindings "GroupActionExecutor" "$GROUP_ACTION_EXECUTOR_ADDRESS"
verify_address_binding "GroupActionExecutor" "$GROUP_ACTION_EXECUTOR_ADDRESS" "GROUP_MANAGER_ADDRESS" "$GROUP_MANAGER_ADDRESS"
verify_address_binding "GroupActionExecutor" "$GROUP_ACTION_EXECUTOR_ADDRESS" "GROUP_MEMBER_RELATION_ADDRESS" "$GROUP_MEMBER_RELATION_ADDRESS"
verify_address_binding "GroupActionExecutor" "$GROUP_ACTION_EXECUTOR_ADDRESS" "GROUP_JOIN_ADDRESS" "$GROUP_JOIN_ADDRESS"

# 7. GroupServiceExecutor.
print_contract_header "7" "GroupServiceExecutor" "$GROUP_SERVICE_EXECUTOR_ADDRESS"
verify_deployed_and_runtime "GroupServiceExecutor" "$GROUP_SERVICE_EXECUTOR_ADDRESS" \
    "${GROUP_SERVICE_LIBRARY_ARGS[@]}"

verify_executor_bindings "GroupServiceExecutor" "$GROUP_SERVICE_EXECUTOR_ADDRESS" \
    "LAUNCH_ADDRESS:$LAUNCH_ADDRESS"

ACTUAL_GAE=$(cast call "$GROUP_SERVICE_EXECUTOR_ADDRESS" "GROUP_ACTION_EXECUTOR_ADDRESS()(address)" --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")
verify_value "groupActionExecutorAddress" "$GROUP_ACTION_EXECUTOR_ADDRESS" "$ACTUAL_GAE" || ((FAILED+=1))

for i in "${!ALL_LIBRARY_NAMES[@]}"; do
    field=${ALL_LIBRARY_FIELDS[$i]}
    lib_name=${ALL_LIBRARY_NAMES[$i]}
    if ! verify_deployed "$lib_name" "${!field}"; then
        FAILED=$((FAILED + 1))
        continue
    fi
    echo -e "  ${GREEN}✓${NC} ${lib_name} deployed"
    verify_library_runtime_matches_artifact "$lib_name" "${!field}" || ((FAILED+=1))
done

echo ""
echo -e "${CYAN}════════════════════════════════════════${NC}"
if [ $FAILED -eq 0 ]; then
    echo -e "${GREEN}✓ All verifications passed${NC}"
    echo -e "${CYAN}════════════════════════════════════════${NC}"
    echo ""
else
    echo -e "${RED}✗ $FAILED verification(s) failed${NC}"
    echo -e "${CYAN}════════════════════════════════════════${NC}"
    echo ""
    exit 1
fi
