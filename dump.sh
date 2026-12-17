#!/usr/bin/env bash
set -euo pipefail
dir=$(cd "$(dirname "$0")" && pwd -P)
usage() {
    echo 'usage: dump.sh [--lang c|cpp|objc] [--std STD] [-I DIR] [-isystem DIR] [-D MACRO] [--prefix SYMBOL] [--call-prefix SYMBOL] [--select FILE_OR_JSON [--templates-only] | --abi-decls | --calls | --filter FILE | --inventory] [--file LABEL] [--base BYTES] SOURCE' >&2
    exit 2
}
lang=c std= prefix= call_prefix= filter= select_arg= templates_only=false label= base=0
inventory=0 abi_decls=0 calls_mode=0
extra_flags=()
while [[ $# -gt 0 ]]; do
    case $1 in
        --inventory) inventory=1; shift; continue ;;
        --abi-decls) abi_decls=1; shift; continue ;;
        --calls) calls_mode=1; shift; continue ;;
        --templates-only) templates_only=true; shift; continue ;;
        --) shift; break ;;
        -I|-D|-isystem|--*) [[ $# -ge 2 ]] || usage ;;
        *) break ;;
    esac
    case $1 in
        --lang) lang=$2 ;;
        --std) std=$2 ;;
        -I|--include-dir) extra_flags+=(-I "$2") ;;
        -isystem) extra_flags+=(-isystem "$2") ;;
        -D) extra_flags+=(-D "$2") ;;
        --prefix|--tag) prefix=$2 ;;
        --call-prefix) call_prefix=$2 ;;
        --select) select_arg=$2 ;;
        --filter) filter=$2 ;;
        --file) label=$2 ;;
        --base) base=$2 ;;
        *) usage ;;
    esac
    shift 2
done
[[ $# == 1 && $1 != -* ]] || usage
[[ $base =~ ^[[:space:]]*(0|[1-9][0-9]*)[[:space:]]*$ ]] || usage
case $lang in
    c)
        std=${std:-c11}
        compiler=(clang "-std=$std") ;;
    cpp|c++)
        std=${std:-c++17}
        compiler=(clang++ "-std=$std") ;;
    objc)
        std=${std:-c11}
        compiler=(clang -x objective-c -fobjc-arc "-std=$std") ;;
    *) usage ;;
esac
if [[ ${#extra_flags[@]} -gt 0 ]]; then compiler+=("${extra_flags[@]}"); fi
compiler+=(-fsyntax-only -Xclang -ast-dump=json)
modes=0
[[ $inventory == 1 ]] && modes=$((modes + 1))
[[ $abi_decls == 1 ]] && modes=$((modes + 1))
[[ $calls_mode == 1 ]] && modes=$((modes + 1))
[[ -n $filter ]] && modes=$((modes + 1))
[[ -n $select_arg ]] && modes=$((modes + 1))
(( modes <= 1 )) || usage

args=(-L "$dir" --arg file "${label:-$1}" --argjson base "$base")
if [[ $inventory == 1 ]]; then
    [[ -z $prefix && -z $call_prefix && $templates_only == false ]] || usage
    args+=(-r -f "$dir/inventory.jq")
elif [[ $abi_decls == 1 ]]; then
    [[ -z $call_prefix && $templates_only == false ]] || usage
    args+=(-c --arg prefix "$prefix" -f "$dir/abi.jq")
elif [[ $calls_mode == 1 ]]; then
    [[ -z $prefix && $templates_only == false ]] || usage
    args+=(-c --arg call_prefix "$call_prefix" --rawfile src "$1" -f "$dir/calls.jq")
elif [[ -n $filter ]]; then
    [[ -z $call_prefix && $templates_only == false ]] || usage
    if [[ -n $prefix ]]; then compiler+=(-Xclang -ast-dump-filter -Xclang "$prefix"); fi
    args+=(-c -f "$filter")
elif [[ -n $select_arg ]]; then
    [[ -z $call_prefix ]] || usage
    if [[ -n $prefix ]]; then compiler+=(-Xclang -ast-dump-filter -Xclang "$prefix"); fi
    if [[ -f $select_arg ]]; then
        names_json=$(jq -c 'if type == "array" then . elif (type == "object" and (.declarations | type) == "array") then [.declarations[].name] else error("select expects JSON array or manifest with declarations") end' "$select_arg")
    else
        names_json=$(jq -c 'if type == "array" then . else error("select expects JSON array") end' <<<"$select_arg")
    fi
    args+=(-c --argjson names "$names_json" --argjson templates_only "$templates_only" -f "$dir/select.jq")
else
    [[ -z $call_prefix && $templates_only == false ]] || usage
    if [[ -n $prefix ]]; then compiler+=(-Xclang -ast-dump-filter -Xclang "$prefix"); fi
    args+=(-c 'include "normalize"; node')
fi
"${compiler[@]}" "$1" | jq "${args[@]}"
